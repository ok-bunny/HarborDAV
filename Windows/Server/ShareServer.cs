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
            if(e is AggregateException rollback) log(rollback.Message);
            else if(ctx.Response.StatusCode==500) log("请求处理失败 · "+e.GetType().Name);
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
        if(req.Method=="PUT") { await Upload(ctx,raw); return; }
        if(req.Method=="PROPFIND") {
            DavState snapshot;
            Node requested;
            await mutate.WaitAsync(ctx.RequestAborted);
            try {
                dav.Expire();
                requested=paths.Resolve(raw);
                snapshot=dav.Snapshot();
            } finally { mutate.Release(); }
            await snapshot.Find(ctx,requested,paths);
            return;
        }
        await mutate.WaitAsync(ctx.RequestAborted);
        try {
            dav.Expire();
            var node=paths.Resolve(raw);
            if(node.Root && req.Method is not ("LOCK" or "UNLOCK" or "PROPPATCH")) throw new DavError(403,"不能修改共享根目录。");
            if(req.Method is not ("LOCK" or "UNLOCK" or "COPY")) dav.EnsureUnlocked(req,node,req.Method is "DELETE" or "MOVE");
            Preconditions(req,node);
            switch(req.Method) {
                case "MKCOL":
                    if(node.Exists) throw new DavError(405,"目标已存在。");
                    if(req.ContentLength>0) throw new DavError(415,"目录不接受内容。");
                    CheckParent(node);
                    Directory.CreateDirectory(node.Disk);
                    res.StatusCode=201;
                    break;
                case "DELETE":
                    if(!node.Exists) throw new DavError(404,"对象不存在。");
                    SharePaths.InspectTree(node.Disk,true);
                    string retired=Stage(node);
                    FileChanges.Run(steps=>{
                        steps.Move(node.Disk,retired);
                        dav.Remove(node.Disk);
                    });
                    Cleanup(retired);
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
    // Only use Cleanup after commit or for a private, uncommitted copy. A
    // cleanup error must not turn a successful operation into a failed request.
    void Cleanup(string path) {
        try {
            if(Directory.Exists(path)) Directory.Delete(path,true);
            else File.Delete(path);
        } catch(Exception e) when (e is IOException or UnauthorizedAccessException) {
            log($"临时文件清理未完成，请核对 {path} · {e.GetType().Name}");
        }
    }
    Node CheckUpload(HttpRequest request,string raw) {
        var node=paths.Resolve(raw);
        if(node.Root) throw new DavError(403,"不能替换共享目录。");
        if(node.Folder || raw.EndsWith('/')) throw new DavError(405,"不能覆盖文件夹。");
        CheckParent(node);
        dav.Expire();
        dav.EnsureUnlocked(request,node);
        Preconditions(request,node);
        if(node.Exists && node.Attributes.HasFlag(FileAttributes.ReadOnly)) throw new DavError(403,"文件只读。");
        return node;
    }
    async Task Upload(HttpContext ctx,string raw) {
        var token=ctx.RequestAborted;
        string temp;
        string? previous;
        FileStream incoming;
        await mutate.WaitAsync(token);
        try {
            var node=CheckUpload(ctx.Request,raw);
            previous=node.Exists?node.ETag:null;
            temp=Stage(node);
            incoming=new FileStream(temp,FileMode.CreateNew,FileAccess.Write,FileShare.None,65536,true);
        } finally { mutate.Release(); }

        // Do not serialize receiving the body with directory browsing or other uploads.
        bool installed=false;
        try {
            await using(incoming) await ctx.Request.Body.CopyToAsync(incoming,token);
            await mutate.WaitAsync(token);
            try {
                var current=CheckUpload(ctx.Request,raw);
                if(previous!=(current.Exists?current.ETag:null)) throw new DavError(412,"上传期间目标文件已更改。");
                if(previous!=null) PreserveHidden(current.Disk,temp);
                var tag=new FileInfo(temp);
                string etag=Node.FileTag(tag.Length,tag.LastWriteTimeUtc);
                File.Move(temp,current.Disk,previous!=null);
                installed=true;
                ctx.Response.StatusCode=previous==null?201:204;
                ctx.Response.Headers.ETag=etag;
            } finally { mutate.Release(); }
        } finally { if(!installed) Cleanup(temp); }
    }
    static void PreserveHidden(string source,string copy) {
        if((File.GetAttributes(source)&FileAttributes.Hidden)!=0)
            File.SetAttributes(copy,File.GetAttributes(copy)|FileAttributes.Hidden);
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
        PreserveHidden(from,to);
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
        bool move=req.Method=="MOVE",deep=move||req.Headers["Depth"]!="0";
        if(target.Root) throw new DavError(403,"不能替换共享目录。");
        if(move && string.Equals(target.Disk,node.Disk,StringComparison.OrdinalIgnoreCase) && target.Name!=node.Name) {
            // A two-step rename also works on shares that ignore a case-only rename.
            // Neither step uses overwrite, including on case-sensitive volumes.
            string middle=Stage(node);
            FileChanges.Run(steps=>{
                steps.Move(node.Disk,middle);
                steps.Move(middle,target.Disk);
            });
            ctx.Response.StatusCode=204;
            return;
        }
        if(SharePaths.Under(target.Disk,node.Disk) || SharePaths.Under(node.Disk,target.Disk))
            throw new DavError(403,"目标目录无效。");
        bool exists=target.Exists;
        if(exists && req.Headers["Overwrite"]=="F") throw new DavError(412,"目标已存在。");
        CheckParent(target);
        dav.EnsureUnlocked(req,target,true);
        bool rename=move && string.Equals(Path.GetPathRoot(node.Disk),Path.GetPathRoot(target.Disk),StringComparison.OrdinalIgnoreCase);
        if(exists) SharePaths.InspectTree(target.Disk,true);
        if(move) SharePaths.InspectTree(node.Disk,!rename);

        string staged=rename?node.Disk:Stage(target);
        string? oldTarget=exists?Stage(target):null;
        string? oldSource=move&&!rename?Stage(node):null;
        bool committed=false;
        try {
            if(!rename) await Copy(node.Disk,staged,deep,ctx.RequestAborted);
            ctx.RequestAborted.ThrowIfCancellationRequested();
            FileChanges.Run(steps=>{
                if(oldTarget!=null) steps.Move(target.Disk,oldTarget);
                if(oldSource!=null) steps.Move(node.Disk,oldSource);
                steps.Move(staged,target.Disk);
                dav.Relocate(node.Disk,target.Disk,move,deep);
            });
            committed=true;
        } finally { if(!rename&&!committed) Cleanup(staged); }
        if(oldTarget!=null) Cleanup(oldTarget);
        if(oldSource!=null) Cleanup(oldSource);
        ctx.Response.StatusCode=exists?204:201;
    }
}
