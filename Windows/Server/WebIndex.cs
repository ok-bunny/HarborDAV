using System.Security.Cryptography;
using System.Text.Json;
using Microsoft.AspNetCore.Http;

namespace HarborDAV;

internal static class Assets {
    internal static byte[] Read(string name) {
        using var file=System.Windows.Application.GetResourceStream(new Uri("Resources/"+name,UriKind.Relative)).Stream;
        using var buffer=new MemoryStream();
        file.CopyTo(buffer);
        return buffer.ToArray();
    }
    internal static readonly byte[] Icon=Read("harbor-mark.ico");
    internal static readonly byte[] Mark=Read("harbor-mark.png");
    internal static readonly string Grain=Convert.ToBase64String(Read("matte-grain.png"));
    internal static readonly string Script=Encoding.UTF8.GetString(Read("browser.js"));
}

internal sealed class WebIndex(Share share,SharePaths paths) {
    internal const string Brand="/.harbordav/brand-v1/mark";
    readonly string source=Convert.ToBase64String(Encoding.UTF8.GetBytes("const harborConfig = "+
        JsonSerializer.Serialize(new {shareID=share.Id.ToString(),readOnly=share.ReadOnly,grain=Assets.Grain})+";\n"+Assets.Script));
    static string H(string text)=>WebUtility.HtmlEncode(text);
    static string Size(long n) {
        double size=n;
        int i=0;
        while(size>=1024 && i<5){size/=1024;i++;}
        return i==0?n.ToString(CultureInfo.InvariantCulture):size.ToString("0.#",CultureInfo.InvariantCulture)+" "+"BKMGTPE"[i];
    }
    sealed record Row(string Name,bool Folder,DateTime Date,long Length);
    public async Task Render(HttpContext ctx,Node folder) {
        var response=ctx.Response;
        string nonce=Convert.ToHexString(RandomNumberGenerator.GetBytes(16));
        response.Headers.CacheControl="no-store";
        response.Headers.ContentSecurityPolicy=$"default-src 'none'; connect-src 'self'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-{nonce}'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'";
        response.ContentType="text/html; charset=utf-8";
        if (HttpMethods.IsHead(ctx.Request.Method)) return;
        string by="N"; bool desc=false,show=false;
        foreach (var field in ctx.Request.QueryString.ToString().TrimStart('?').Split('&',';')) {
            if(field is "C=N" or "C=M" or "C=S") by=field[2..];
            if(field=="O=D") desc=true;
            if(field=="showHidden=1") show=true;
        }
        string query(string key,bool reverse,bool include) =>
            $"?C={key};O={(reverse?"D":"A")}"+(include?";showHidden=1":"");
        var rows=new List<Row>();
        foreach(var item in paths.Children(folder,false)) {
            try {
                if(!show && item.Hidden) continue;
                bool dir=item.Folder;
                rows.Add(new(item.Name,dir,item.Modified.ToLocalTime(),dir?0:new FileInfo(item.Disk).Length));
            } catch(Exception e) when(e is IOException or UnauthorizedAccessException) { }
        }
        rows.Sort((x,y)=>{
            if(x.Folder!=y.Folder) return x.Folder?-1:1;
            int c=by switch {"M"=>x.Date.CompareTo(y.Date),"S"=>x.Length.CompareTo(y.Length),_=>0};
            if(c==0) c=StringComparer.CurrentCultureIgnoreCase.Compare(x.Name,y.Name);
            return desc?-c:c;
        });
        var html=new StringBuilder(60000);
        string title=H(folder.Name);
        html.Append("<!doctype html><html lang='zh-CN'><head><meta charset='utf-8'><meta name='color-scheme' content='dark'><meta name='theme-color' content='#1c2837'>")
            .Append("<style>:root{color-scheme:dark;--canvas:#1c2837;--ink:#edf4f9;background-color:var(--canvas);color:var(--ink)}</style>")
            .Append($"<title>{title} · HarborDAV</title><link rel='icon' type='image/x-icon' href='{Brand}.ico?v=2'><link rel='apple-touch-icon' sizes='180x180' href='{Brand}.png?v=2'>")
            .Append($"<script nonce='{nonce}' src='data:application/javascript;base64,").Append(source).Append("'></script></head><body><h1>").Append(title).Append("</h1>");
        if (folder.Url=="/" && paths.Mounts.Count>0) {
            html.Append("<nav id='hd-mounts' aria-label='附加目录'><h2>附加目录</h2><ul>");
            foreach (string name in paths.Mounts.Keys)
                html.Append($"<li><a href='/{Uri.EscapeDataString(name)}/'>{H(name)}</a></li>");
            html.Append("</ul></nav><noscript><h2>主目录</h2></noscript>");
        }
        html.Append($"<noscript><a href='{query(by,desc,!show)}'>{(show?"不显示隐藏文件":"显示隐藏文件")}</a></noscript><table><thead><tr>");
        foreach(var (key,label) in new[]{("N","Name"),("M","Last modified"),("S","Size")})
            html.Append($"<th><a href='{query(key,key==by&&!desc,show)}'>{label}</a></th>");
        html.Append("</tr></thead><tbody>");
        if(folder.Url!="/") html.Append($"<tr><td><a href='{folder.Url[..(folder.Url.LastIndexOf('/')+1)]}'>Parent Directory</a></td><td></td><td></td></tr>");
        foreach(var row in rows) {
            string suffix=row.Folder?"/":"";
            html.Append($"<tr><td><a href='{Uri.EscapeDataString(row.Name)}{suffix}'>{H(row.Name)}{suffix}</a></td><td>{row.Date:yyyy-MM-dd HH:mm}</td><td>{(row.Folder?"-":Size(row.Length))}</td></tr>");
        }
        html.Append("</tbody></table></body></html>");
        await response.WriteAsync(html.ToString(),ctx.RequestAborted);
    }
}
