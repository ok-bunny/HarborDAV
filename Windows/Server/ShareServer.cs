using System.Security.Cryptography.X509Certificates;
using Microsoft.AspNetCore.Builder;
using Microsoft.AspNetCore.Hosting;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;
using Microsoft.AspNetCore.StaticFiles;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;
using Microsoft.Net.Http.Headers;

namespace HarborDAV;

internal sealed class ShareServer : IAsyncDisposable {
    const string ReadMethods="OPTIONS, GET, HEAD, PROPFIND";
    const string WriteMethods=", PUT, MKCOL, COPY, MOVE, DELETE, PROPPATCH, LOCK, UNLOCK";
    static readonly FileExtensionContentTypeProvider Types=new();
    public static string Mime(string path)=>Types.TryGetContentType(path,out var mime)?mime:"application/octet-stream";
    readonly Share share;
    readonly SharePaths paths;
    readonly DavState dav;
    readonly Access access;
    readonly WebIndex web;
    readonly Action<string> log;
    readonly SemaphoreSlim mutate=new(1);
    readonly WebApplication app;
    readonly X509Certificate2? certificate;

    ShareServer(Share settings,Store store,Action<string> logger) {
        share=settings;
        share.Validate();
        log=logger;
        paths=new(share,store.Root);
        string state=store.State(share.Id);
        dav=new(state);
        access=new(share);
        web=new(share,paths);
        certificate=Identity.Certificate(share,state);
        var builder=WebApplication.CreateSlimBuilder(new WebApplicationOptions { Args=[],ContentRootPath=AppContext.BaseDirectory });
        builder.Configuration.Sources.Clear();
        builder.Logging.ClearProviders();
        builder.WebHost.UseKestrelHttpsConfiguration();
        builder.WebHost.ConfigureKestrel(options=>{
            options.AddServerHeader=false;
            options.Limits.MaxRequestBodySize=null;
            options.Limits.KeepAliveTimeout=TimeSpan.FromSeconds(15);
            options.Listen(IPAddress.Parse(share.Host),share.Port,listen=>{
                listen.Protocols=Microsoft.AspNetCore.Server.Kestrel.Core.HttpProtocols.Http1;
                if (certificate!=null) listen.UseHttps(certificate);
            });
        });
        app=builder.Build();
        app.Run(Handle);
    }
    public static async Task<ShareServer> StartAsync(Share settings, Store store, Action<string> log) {
        var server=new ShareServer(settings,store,log);
        try { await server.app.StartAsync(); return server; }
        catch(Exception ex) {
            await server.DisposeAsync();
            if (ex is IOException) throw new InvalidOperationException("无法启动共享，请检查监听地址和端口是否可用。",ex);
            throw;
        }
    }
    public async ValueTask DisposeAsync() {
        try { await app.StopAsync(TimeSpan.FromSeconds(5)); }
        finally { await app.DisposeAsync(); certificate?.Dispose(); }
    }
    async Task Handle(HttpContext ctx) {
        var req=ctx.Request;
        string raw=(ctx.Features.Get<IHttpRequestFeature>()?.RawTarget??"/").Split('?',2)[0];
        try {
            ctx.Response.Headers["X-Content-Type-Options"]="nosniff";
            ctx.Response.Headers["Referrer-Policy"]="no-referrer";
            ctx.Response.Headers.ContentSecurityPolicy="sandbox allow-downloads; default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; media-src 'self'";
            await Route(ctx,raw);
        } catch(OperationCanceledException) when (ctx.RequestAborted.IsCancellationRequested) { }
        catch(Exception e) {
            if(ctx.Response.HasStarted) {ctx.Abort();return;}
            ctx.Response.Clear();
            ctx.Response.StatusCode=e switch {
                DavError err=>err.Status, UnauthorizedAccessException=>403,
                Microsoft.AspNetCore.Http.BadHttpRequestException bad=>bad.StatusCode,
                FileNotFoundException=>404,DirectoryNotFoundException=>409,
                PathTooLongException=>414,IOException io when (io.HResult&65535)==112=>507,
                IOException=>409,ArgumentException=>400,_=>500
            };
            if(ctx.Response.StatusCode==500) log("请求处理失败 · "+e.GetType().Name);
        } finally {
            string label=raw.Length>320?raw[..320]+"…":raw;
            log($"{ctx.Connection.RemoteIpAddress}  {req.Method}  {label}  {ctx.Response.StatusCode}");
        }
    }
    async Task Route(HttpContext ctx,string raw) {
        var req=ctx.Request;
        var res=ctx.Response;
        bool read=req.Method is "HEAD" or "GET";
        if(read && (raw is WebIndex.Brand+".ico" or WebIndex.Brand+".png" ||
            raw=="/favicon.ico"&&!paths.Mounts.ContainsKey("favicon.ico")&&!paths.Resolve("/favicon.ico").Exists)) {
            bool png=raw.EndsWith(".png",StringComparison.Ordinal);
            var bytes=png?Assets.Mark:Assets.Icon;
            res.ContentType=png?"image/png":"image/x-icon";
            res.ContentLength=bytes.Length;
            res.Headers.CacheControl="public, no-cache";
            if(req.Method!="HEAD") await res.Body.WriteAsync(bytes,ctx.RequestAborted);
            return;
        }
        if(!access.Allow(ctx)) return;
        if(req.Method=="OPTIONS") {
            res.Headers["DAV"]="1, 2";
            res.Headers["MS-Author-Via"]="DAV";
            res.Headers.Allow=ReadMethods+(share.ReadOnly?"":WriteMethods);
            res.StatusCode=200;res.ContentLength=0;
            return;
        }
        if(read) {
            var node=paths.Resolve(raw);
            if(node.Folder) {
                if(!raw.EndsWith('/')) {
                    res.Redirect(node.Url+"/"+req.QueryString);
                    return;
                }
                await web.Render(ctx,node);
            } else {
                if(!node.Exists || raw.EndsWith('/')) throw new DavError(404,"文件不存在。");
                var stream=new FileStream(node.Disk,FileMode.Open,FileAccess.Read,FileShare.Read|FileShare.Delete,65536,true);
                await using (stream) {
                    await Results.File(stream, Mime(node.Disk),lastModified:node.Modified,
                        entityTag:new EntityTagHeaderValue(node.ETag),enableRangeProcessing:true).ExecuteAsync(ctx);
                }
            }
            return;
        }
        if(share.ReadOnly && req.Method!="PROPFIND") throw new DavError(405,"只读访问。");
        await mutate.WaitAsync(ctx.RequestAborted);
        try {
            dav.Expire();
            var node=paths.Resolve(raw);
            if(req.Method=="PROPFIND") { await dav.Find(ctx,node,paths);return; }
            if(node.Root && req.Method is not ("LOCK" or "UNLOCK" or "PROPPATCH")) throw new DavError(403,"不能修改共享根目录。");
            if(req.Method is not ("LOCK" or "UNLOCK" or "COPY")) dav.EnsureUnlocked(req,node,req.Method is "DELETE" or "MOVE");
            Preconditions(req,node);
            switch(req.Method) {
                case "PUT":
                    if(node.Folder || raw.EndsWith('/')) throw new DavError(405,"不能覆盖文件夹。");
                    await Upload(ctx,node);
                    break;
                case "MKCOL":
                    if(node.Exists) throw new DavError(405,"目标已存在。");
                    if(req.ContentLength>0) throw new DavError(415,"目录不接受内容。");
                    CheckParent(node);
                    Directory.CreateDirectory(node.Disk);
                    res.StatusCode=201;
                    break;
                case "DELETE":
                    if(!node.Exists) throw new DavError(404,"对象不存在。");
                    SharePaths.InspectTree(node.Disk);
                    Delete(node.Disk);
                    dav.Removed(node.Disk);
                    res.StatusCode=204;
                    break;
                case "COPY":case "MOVE": await Transfer(ctx,node);break;
                case "PROPPATCH":await dav.Patch(ctx,node);break;
                case "LOCK":CheckParent(node);await dav.Lock(ctx,node);break;
                case "UNLOCK":dav.Unlock(ctx,node);break;
                default:throw new DavError(405,"不支持此操作。");
            }
        } finally { mutate.Release(); }
    }
    static void CheckParent(Node node) {
        if(!node.Root && !Directory.Exists(Path.GetDirectoryName(node.Disk))) throw new DavError(409,"上级目录不存在。");
    }
    static void Preconditions(HttpRequest req,Node node) {
        bool ExistsMatch(string value)=>node.Exists && value.Split(',').Any(part=>part.Trim()=="*" || part.Trim()==node.ETag);
        if(req.Headers.IfMatch.Count>0 && !ExistsMatch(req.Headers.IfMatch.ToString()) ||
           req.Headers.IfNoneMatch.Count>0 && ExistsMatch(req.Headers.IfNoneMatch.ToString()))
            throw new DavError(412,"文件版本已更改。");
    }
    static string Stage(Node node)=>Path.Combine(Path.GetDirectoryName(node.Disk)!,".harbordav-"+Guid.NewGuid().ToString("N"));
    async Task Upload(HttpContext ctx,Node node) {
        CheckParent(node);
        string temp=Stage(node);
        bool exists=node.Exists;
        try {
            await using(var stream=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None,65536,true))
                await ctx.Request.Body.CopyToAsync(stream,ctx.RequestAborted);
            var current=paths.Resolve(node.Url);
            Preconditions(ctx.Request,current);
            File.Move(temp,current.Disk,exists && ctx.Request.Headers.IfNoneMatch!="*");
            ctx.Response.StatusCode=exists?204:201;
            ctx.Response.Headers.ETag=current.ETag;
        } finally { File.Delete(temp); }
    }
    static void Delete(string path) {
        if(Directory.Exists(path)) Directory.Delete(path,true);
        else File.Delete(path);
    }
    static async Task Copy(string from,string to,bool deep,CancellationToken token) {
        token.ThrowIfCancellationRequested();
        if(Directory.Exists(from)) {
            Directory.CreateDirectory(to);
            if(deep) foreach(var item in new DirectoryInfo(from).EnumerateFileSystemInfos()) {
                if((item.Attributes&FileAttributes.ReparsePoint)!=0 || !SharePaths.ValidName(item.Name))
                    throw new DavError(403,"无法复制受保护的项目。");
                await Copy(item.FullName,Path.Combine(to,item.Name),true,token);
            }
        } else {
            await using var source=new FileStream(from,FileMode.Open,FileAccess.Read,FileShare.Read,65536,true);
            await using var output=new FileStream(to,FileMode.CreateNew,FileAccess.Write,FileShare.None,65536,true);
            await source.CopyToAsync(output,token);
        }
        File.SetLastWriteTimeUtc(to,File.GetLastWriteTimeUtc(from));
    }
    async Task Transfer(HttpContext ctx,Node node) {
        if(!node.Exists) throw new DavError(404,"对象不存在。");
        var req=ctx.Request;
        string destination=req.Headers["Destination"].ToString();
        if(!destination.StartsWith('/')) {
            if(!Uri.TryCreate(destination,UriKind.Absolute,out var uri) ||
                !string.Equals(uri.Scheme,req.Scheme,StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(uri.Authority,req.Host.Value,StringComparison.OrdinalIgnoreCase) || uri.UserInfo.Length>0)
                throw new DavError(502,"目标必须位于同一共享。");
            destination=uri.AbsolutePath;
        }
        var target=paths.Resolve(destination);
        if(target.Root || SharePaths.Under(target.Disk,node.Disk) || SharePaths.Under(node.Disk,target.Disk)) throw new DavError(403,"目标目录无效。");
        bool exists=target.Exists,move=req.Method=="MOVE",deep=move||req.Headers["Depth"]!="0";
        if(exists && req.Headers["Overwrite"]=="F") throw new DavError(412,"目标已存在。");
        CheckParent(target);
        dav.EnsureUnlocked(req,target,true);
        SharePaths.InspectTree(node.Disk);
        SharePaths.InspectTree(target.Disk);
        bool rename=move && string.Equals(Path.GetPathRoot(node.Disk),Path.GetPathRoot(target.Disk),StringComparison.OrdinalIgnoreCase);
        string temp=rename?node.Disk:Stage(target), backup=Stage(target);
        try {
            if(!rename) await Copy(node.Disk,temp,deep,ctx.RequestAborted);
            if(exists) MoveLocal(target.Disk,backup);
            try { MoveLocal(temp,target.Disk); }
            catch { if(exists) MoveLocal(backup,target.Disk); throw; }
            if(exists) Delete(backup);
            if(move&&!rename) Delete(node.Disk);
            dav.Transfer(node.Disk,target.Disk,move,deep);
            ctx.Response.StatusCode=exists?204:201;
        } finally { if(!rename) Delete(temp); }
    }
    static void MoveLocal(string from,string to) {
        if(Directory.Exists(from)) Directory.Move(from,to);
        else File.Move(from,to);
    }
}
