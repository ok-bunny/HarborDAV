using System.Text.Json;
using System.Xml;
using System.Xml.Linq;
using Microsoft.AspNetCore.Http;

namespace HarborDAV;

// Writers replace dictionaries instead of mutating a view in use by PROPFIND.
internal sealed class DavState {
    static readonly XNamespace D="DAV:", M="urn:schemas-microsoft-com:";
    static readonly StringComparer CI=StringComparer.OrdinalIgnoreCase;
    readonly string file;
    Dictionary<string,Dictionary<string,string>> extra;
    sealed record Lease(string Token,Node Target,bool Deep,XElement? Owner,DateTime Expires) {
        public bool Applies(string disk)=>Deep?SharePaths.Under(disk,Target.Disk):CI.Equals(disk,Target.Disk);
        public XElement Xml()=>new(D+"activelock",new XElement(D+"locktype",new XElement(D+"write")),
            new XElement(D+"lockscope",new XElement(D+"exclusive")),new XElement(D+"depth",Deep?"infinity":"0"),
            Owner,new XElement(D+"timeout","Second-"+Math.Max(1,(int)(Expires-DateTime.UtcNow).TotalSeconds)),
            new XElement(D+"locktoken",new XElement(D+"href",Token)),
            new XElement(D+"lockroot",new XElement(D+"href",Target.Href)));
    }
    readonly List<Lease> locks=[];
    public DavState(string state) {
        file=Path.Combine(state,"properties.json");
        extra=File.Exists(file) ? new(JsonSerializer.Deserialize<Dictionary<string,Dictionary<string,string>>>(File.ReadAllBytes(file))!,CI) : new(CI);
    }
    DavState(DavState live) {
        file=live.file;
        extra=live.extra;
        locks=[..live.locks];
    }
    public DavState Snapshot()=>new(this);
    public void Expire()=>locks.RemoveAll(x=>x.Expires<=DateTime.UtcNow);
    static bool Token(HttpRequest req, Lease lease) {
        string condition=req.Headers["If"].ToString();
        return !condition.Contains("Not ",StringComparison.OrdinalIgnoreCase) && condition.Contains("<"+lease.Token+">",StringComparison.Ordinal);
    }
    public void EnsureUnlocked(HttpRequest req, Node node,bool subtree=false) {
        if(locks.Any(x=>(x.Applies(node.Disk) || subtree&&SharePaths.Under(x.Target.Disk,node.Disk))&&!Token(req,x)))
            throw new DavError(423,"文件已锁定。");
    }
    void Commit(Dictionary<string,Dictionary<string,string>> next) {
        Store.Write(file,JsonSerializer.SerializeToUtf8Bytes(next));
        extra=next;
    }
    public void Remove(string disk)=>Relocate(disk,null,true,true);
    public void Relocate(string source,string? dest,bool move,bool deep) {
        bool Affected(string path)=>(move && SharePaths.Under(path,source)) ||
            (dest!=null && SharePaths.Under(path,dest));
        if(extra.Count>0) {
            Dictionary<string,Dictionary<string,string>>? next=null;
            foreach (var (key,values) in extra) {
                bool copy=dest!=null && (deep?SharePaths.Under(key,source):CI.Equals(key,source));
                if(!copy && !Affected(key)) continue;
                next??=new(extra,CI);
                if(Affected(key)) next.Remove(key);
                if(copy) next[dest+key[source.Length..]]=values;
            }
            if(next!=null) Commit(next);
        }
        locks.RemoveAll(x=>Affected(x.Target.Disk));
    }
    static async Task<XElement?> Read(HttpRequest req) {
        if(req.ContentLength>1024*1024) throw new DavError(413,"请求过大。");
        using var ms=new MemoryStream();
        byte[] buffer=new byte[8192];
        int size;
        while((size=await req.Body.ReadAsync(buffer,req.HttpContext.RequestAborted))>0) {
            if(ms.Length+size>1024*1024) throw new DavError(413,"请求过大。");
            ms.Write(buffer,0,size);
        }
        if(ms.Length==0) return null;
        ms.Position=0;
        try {
            using var reader=XmlReader.Create(ms,new XmlReaderSettings{DtdProcessing=DtdProcessing.Prohibit,XmlResolver=null,MaxCharactersInDocument=1024*1024});
            var e=XElement.Load(reader);
            if(e.Descendants().Take(10001).Count()>10000) throw new DavError(413,"请求过大。");
            return e;
        } catch(XmlException) { throw new DavError(400,"属性格式无效。"); }
    }
    static async Task Send(HttpContext ctx,XElement root,int status=207) {
        root.SetAttributeValue(XNamespace.Xmlns+"D",D.NamespaceName);
        root.SetAttributeValue(XNamespace.Xmlns+"Z",M.NamespaceName);
        ctx.Response.ContentType="application/xml; charset=utf-8";
        ctx.Response.StatusCode=status;
        await ctx.Response.WriteAsync("<?xml version=\"1.0\" encoding=\"utf-8\"?>"+root.ToString(SaveOptions.DisableFormatting),ctx.RequestAborted);
    }
    static XElement PropStat(string status,IEnumerable<XElement> fields)=>new(D+"propstat",new XElement(D+"prop",fields),new XElement(D+"status","HTTP/1.1 "+status));
    static XElement Reply(Node node)=>new(D+"response",new XElement(D+"href",node.Href));
    XElement Describe(Node node,XElement? query) {
        bool dir=node.Folder;
        List<XElement> fields=[
            new(D+"displayname",node.Name),
            new(D+"resourcetype",dir?new XElement(D+"collection"):null),
            new(D+"getcontenttype",dir?"httpd/unix-directory":ShareServer.Mime(node.Disk)),
            new(D+"getlastmodified",node.Modified.ToString("R",CultureInfo.InvariantCulture)),
            new(D+"creationdate",node.Created.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'",CultureInfo.InvariantCulture)),
            new(D+"getetag",node.ETag),
            new(M+"Win32FileAttributes",((uint)node.Attributes).ToString("X8")),
            new(M+"Win32CreationTime",node.Created.ToString("R",CultureInfo.InvariantCulture)),
            new(M+"Win32LastModifiedTime",node.Modified.ToString("R",CultureInfo.InvariantCulture)),
            new(M+"Win32LastAccessTime",node.Accessed.ToString("R",CultureInfo.InvariantCulture)),
            new(D+"supportedlock",new XElement(D+"lockentry",new XElement(D+"lockscope",new XElement(D+"exclusive")),new XElement(D+"locktype",new XElement(D+"write")))),
            new(D+"lockdiscovery",locks.Where(l=>l.Applies(node.Disk)).Select(l=>l.Xml()))
        ];
        if(!dir) fields.Add(new(D+"getcontentlength",node.Length));
        if(extra.TryGetValue(node.Disk,out var values)) foreach(var prop in values.Values) fields.Add(XElement.Parse(prop));
        var reply=Reply(node);
        if(query?.Element(D+"propname")!=null) reply.Add(PropStat("200 OK",fields.Select(x=>new XElement(x.Name))));
        else if(query?.Element(D+"prop") is XElement requested) {
            var names=requested.Elements().Select(x=>x.Name).ToHashSet();
            var found=fields.Where(x=>names.Contains(x.Name)).ToList();
            if(found.Count>0) reply.Add(PropStat("200 OK",found));
            names.ExceptWith(found.Select(x=>x.Name));
            if(names.Count>0) reply.Add(PropStat("404 Not Found",names.Select(n=>new XElement(n))));
        } else reply.Add(PropStat("200 OK",fields));
        return reply;
    }
    public async Task Find(HttpContext ctx,Node node,SharePaths paths) {
        if(!node.Exists) throw new DavError(404,"找不到资源。");
        string depth=ctx.Request.Headers["Depth"].ToString();
        if(depth=="infinity") { await Send(ctx,new XElement(D+"error",new XElement(D+"propfind-finite-depth")),403);return; }
        if(depth is not ("" or "0" or "1")) throw new DavError(400,"Depth 无效。");
        var query=await Read(ctx.Request);
        var result=new XElement(D+"multistatus",Describe(node,query));
        if(node.Folder && depth!="0") foreach(var child in paths.Children(node,true)) {
            try { result.Add(Describe(child,query)); }
            catch(Exception e) when(e is IOException or UnauthorizedAccessException) { }
        }
        await Send(ctx,result);
    }
    public async Task Patch(HttpContext ctx,Node node) {
        if(!node.Exists) throw new DavError(404,"找不到资源。");
        var request=await Read(ctx.Request)??throw new DavError(400,"缺少属性。");
        var old=extra.GetValueOrDefault(node.Disk);
        var fields=old is null ? new Dictionary<string,string>() : new(old);
        var changed=new List<XElement>();
        var changes=new Dictionary<string,DateTime>();
        FileAttributes? attributes=null;
        foreach(var item in request.Elements()) {
            if(item.Name!=D+"set" && item.Name!=D+"remove") throw new DavError(400,"属性操作无效。");
            foreach(var field in item.Element(D+"prop")?.Elements()??[]) {
                if (field.Name.Namespace==D) throw new DavError(403,"无法修改系统属性。");
                if (field.Name==M+"Win32FileAttributes") {
                    if (!uint.TryParse(field.Value,NumberStyles.HexNumber,CultureInfo.InvariantCulture,out uint raw))
                        throw new DavError(400,"文件属性无效。");
                    const FileAttributes editable=FileAttributes.Hidden|FileAttributes.ReadOnly|FileAttributes.Archive;
                    var attr=(node.Attributes&~(editable|FileAttributes.Normal))|((FileAttributes)raw&editable);
                    attributes=attr==0?FileAttributes.Normal:attr;
                } else if(field.Name.Namespace==M && field.Name.LocalName is "Win32LastModifiedTime" or "Win32CreationTime" or "Win32LastAccessTime") {
                    if (!DateTimeOffset.TryParse(field.Value,CultureInfo.InvariantCulture,DateTimeStyles.AssumeUniversal,out var stamp))
                        throw new DavError(400,"时间戳无效。");
                    changes[field.Name.LocalName]=stamp.UtcDateTime;
                } else if(item.Name==D+"remove") fields.Remove(field.Name.ToString());
                else fields[field.Name.ToString()]=field.ToString(SaveOptions.DisableFormatting);
                changed.Add(new XElement(field.Name));
            }
        }
        if(changed.Count==0) throw new DavError(400,"缺少属性。");
        if(fields.Count>256||fields.Values.Sum(v=>v.Length)>1024*1024) throw new DavError(507,"属性过大。");
        bool customChanged=(old?.Count??0)!=fields.Count || fields.Any(p=>old?.GetValueOrDefault(p.Key)!=p.Value);
        FileChanges.Run(transaction=>{
            foreach(var (name,stamp) in changes) {
                switch(name) {
                    case "Win32LastModifiedTime":transaction.Set(node.Modified,stamp,t=>File.SetLastWriteTimeUtc(node.Disk,t));break;
                    case "Win32CreationTime":transaction.Set(node.Created,stamp,t=>File.SetCreationTimeUtc(node.Disk,t));break;
                    case "Win32LastAccessTime":transaction.Set(node.Accessed,stamp,t=>File.SetLastAccessTimeUtc(node.Disk,t));break;
                }
            }
            if(attributes.HasValue)
                transaction.Set(node.Attributes,attributes.Value,a=>File.SetAttributes(node.Disk,a));
            if(!customChanged) return;
            var next=new Dictionary<string,Dictionary<string,string>>(extra,CI);
            if(fields.Count==0) next.Remove(node.Disk);
            else next[node.Disk]=fields;
            Commit(next);
        });
        var reply=Reply(node);
        reply.Add(PropStat("200 OK",changed));
        await Send(ctx,new XElement(D+"multistatus",reply));
    }
    public async Task Lock(HttpContext ctx,Node node) {
        var request=await Read(ctx.Request);
        DateTime end=DateTime.UtcNow.AddMinutes(30);
        var time=ctx.Request.Headers["Timeout"].ToString();
        if(time.StartsWith("Second-",StringComparison.OrdinalIgnoreCase) && int.TryParse(time[7..].Split(',')[0],out int secs))
            end=DateTime.UtcNow.AddSeconds(Math.Clamp(secs,1,3600));
        bool deep=ctx.Request.Headers["Depth"]!="0";
        Lease active;
        int status=200;
        if(request==null) {
            var old=locks.FirstOrDefault(l=>CI.Equals(l.Target.Disk,node.Disk)&&Token(ctx.Request,l))??throw new DavError(412,"缺少有效的锁令牌。");
            active=old with {Expires=end};
            locks.Remove(old);
        } else {
            if(request.Element(D+"lockscope")?.Element(D+"exclusive")==null || request.Element(D+"locktype")?.Element(D+"write")==null)
                throw new DavError(400,"仅支持独占写锁。");
            if(locks.Any(l=>l.Applies(node.Disk) || (deep && SharePaths.Under(l.Target.Disk,node.Disk)))) throw new DavError(423,"资源已锁定。");
            if(!node.Exists) {
                using var created=new FileStream(node.Disk,FileMode.CreateNew);
                status=201;
            }
            active=new("opaquelocktoken:"+Guid.NewGuid(),node,deep,request.Element(D+"owner"),end);
        }
        locks.Add(active);
        ctx.Response.Headers["Lock-Token"]="<"+active.Token+">";
        await Send(ctx,new XElement(D+"prop",new XElement(D+"lockdiscovery",active.Xml())),status);
    }
    public void Unlock(HttpContext ctx,Node node) {
        var token=ctx.Request.Headers["Lock-Token"].ToString().Trim().Trim('<','>');
        if(locks.RemoveAll(x=>CI.Equals(x.Target.Disk,node.Disk)&&x.Token==token)==0) throw new DavError(409,"锁令牌不匹配。");
        ctx.Response.StatusCode=204;
    }
}
