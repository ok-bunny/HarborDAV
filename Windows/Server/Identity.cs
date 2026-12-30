using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.RegularExpressions;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Http.Features;

namespace HarborDAV;

internal static class Identity {
    private static byte[] Seal(Guid id, byte[] data) => ProtectedData.Protect(data, id.ToByteArray(), DataProtectionScope.CurrentUser);
    private static byte[] Open(Guid id, byte[] data) => ProtectedData.Unprotect(data, id.ToByteArray(), DataProtectionScope.CurrentUser);
    // Digest requires the HA1 verifier. Keep it protected by the current Windows user.
    internal static string Hash(string input) => Convert.ToHexStringLower(MD5.HashData(Encoding.UTF8.GetBytes(input)));
    internal static string Credentials(Guid id, string user, string password) {
        if (string.IsNullOrWhiteSpace(user) || user!=user.Trim() || user.Any(char.IsControl) || user.Contains(':') || user.Length>255)
            throw new InvalidOperationException("用户名不能为空或包含冒号、首尾空格、控制字符。");
        if (password.Length==0 || password.IndexOfAny(['\n','\r','\0'])>=0)
            throw new InvalidOperationException("密码不能为空或包含换行、空字符。");
        return Convert.ToBase64String(Seal(id, Encoding.ASCII.GetBytes(Hash(user+":HarborDAV:"+password))));
    }
    internal static string Verifier(Share share) => Encoding.ASCII.GetString(Open(share.Id, Convert.FromBase64String(share.Credential!)));

    static X509Certificate2 Load(byte[] pfx,string? password) =>
        X509CertificateLoader.LoadPkcs12(pfx,password,X509KeyStorageFlags.UserKeySet | X509KeyStorageFlags.Exportable);
    public static string Import(Guid id, string file, string password) {
        using var cert=Load(File.ReadAllBytes(file),password);
        if (!cert.HasPrivateKey || cert.NotAfter<DateTime.Now || cert.NotBefore>DateTime.Now)
            throw new InvalidOperationException("请导入有效且带有私钥的服务器证书。");
        return Convert.ToBase64String(Seal(id,cert.Export(X509ContentType.Pfx)));
    }
    public static X509Certificate2? Certificate(Share share,string state) {
        if (share.Tls==TlsMode.Off) return null;
        if (share.Tls==TlsMode.Imported) return Load(Open(share.Id,Convert.FromBase64String(share.Certificate!)),null);
        var ips=new HashSet<string>{"127.0.0.1"};
        if (share.Host=="0.0.0.0") ips.UnionWith(Networks.List().Select(i=>i.IP)); else ips.Add(share.Host);
        string path=Path.Combine(state,"localhost.dat");
        if (File.Exists(path)) {
            var current=Load(Open(share.Id,File.ReadAllBytes(path)),null);
            if (current.NotAfter>DateTime.Now.AddDays(1) && ips.All(ip=>current.MatchesHostname(ip))) return current;
            current.Dispose();
        }
        using var key=RSA.Create(3072);
        var request=new CertificateRequest("CN=HarborDAV",key,HashAlgorithmName.SHA256,RSASignaturePadding.Pkcs1);
        var alt=new SubjectAlternativeNameBuilder();
        alt.AddDnsName("localhost");
        foreach (var ip in ips) alt.AddIpAddress(IPAddress.Parse(ip));
        request.CertificateExtensions.Add(alt.Build());
        request.CertificateExtensions.Add(new X509BasicConstraintsExtension(false,false,0,true));
        request.CertificateExtensions.Add(new X509KeyUsageExtension(X509KeyUsageFlags.DigitalSignature|X509KeyUsageFlags.KeyEncipherment,true));
        request.CertificateExtensions.Add(new X509EnhancedKeyUsageExtension(new OidCollection{new Oid("1.3.6.1.5.5.7.3.1")},false));
        using var created=request.CreateSelfSigned(DateTimeOffset.UtcNow.AddMinutes(-5),DateTimeOffset.UtcNow.AddDays(365));
        byte[] data=created.Export(X509ContentType.Pfx);
        Store.Write(path,Seal(share.Id,data));
        return Load(data,null);
    }
}

internal sealed class Access(Share share) {
    readonly string ha1=share.Authentication?Identity.Verifier(share):"";
    sealed class Challenge {
        public readonly DateTime Until=DateTime.UtcNow.AddMinutes(10);
        public readonly HashSet<string> Seen=new(StringComparer.Ordinal);
    }
    readonly Dictionary<string,Challenge> nonces=new();
    static readonly Regex Parameter=new("""\G\s*,?\s*([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|([^,\s]+))""",RegexOptions.CultureInvariant,TimeSpan.FromMilliseconds(100));
    static bool Matches(string s,string expected) => s.Length==expected.Length &&
        CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(s),Encoding.ASCII.GetBytes(expected));

    public bool Allow(HttpContext ctx) {
        if (!share.Authentication) return true;
        string header=ctx.Request.Headers.Authorization.ToString();
        if (!share.Digest) {
            if (header.StartsWith("Basic ",StringComparison.OrdinalIgnoreCase)) {
                try {
                    string value=Encoding.UTF8.GetString(Convert.FromBase64String(header[6..]));
                    if (value.StartsWith(share.Username+":",StringComparison.Ordinal) &&
                        Matches(Identity.Hash(share.Username+":HarborDAV:"+value[(share.Username.Length+1)..]),ha1)) return true;
                } catch(FormatException) { }
            }
            ctx.Response.Headers.WWWAuthenticate="Basic realm=\"HarborDAV\", charset=\"UTF-8\"";
        } else {
            if (header.StartsWith("Digest ",StringComparison.OrdinalIgnoreCase) && Digest(ctx.Request,header[7..])) return true;
            string nonce=Convert.ToHexStringLower(RandomNumberGenerator.GetBytes(24));
            lock(nonces) {
                foreach (var k in nonces.Where(p=>p.Value.Until<=DateTime.UtcNow).Select(p=>p.Key).ToList()) nonces.Remove(k);
                if(nonces.Count>=1024) nonces.Remove(nonces.Keys.First());
                nonces[nonce]=new Challenge();
            }
            ctx.Response.Headers.WWWAuthenticate=$"Digest realm=\"HarborDAV\", nonce=\"{nonce}\", algorithm=MD5, qop=\"auth\", charset=UTF-8";
        }
        ctx.Response.StatusCode=401;
        return false;
    }

    bool Digest(HttpRequest req,string raw) {
        if (raw.Length>8192) return false;
        var fields=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
        foreach (Match m in Parameter.Matches(raw)) fields[m.Groups[1].Value]=m.Groups[2].Success?m.Groups[2].Value:m.Groups[3].Value;
        string Get(string name)=>fields.GetValueOrDefault(name,"");
        string uri=Get("uri"),nc=Get("nc"),cn=Get("cnonce"),nonce=Get("nonce");
        if (Get("username")!=share.Username || Get("realm")!="HarborDAV" || Get("qop")!="auth" ||
            uri!=req.HttpContext.Features.Get<IHttpRequestFeature>()?.RawTarget || nc.Length!=8 ||
            !uint.TryParse(nc,NumberStyles.AllowHexSpecifier,CultureInfo.InvariantCulture,out var count) || count==0 ||
            cn.Length is < 1 or > 192) return false;
        lock(nonces) {
            if(!nonces.TryGetValue(nonce,out var c)||c.Until<=DateTime.UtcNow||c.Seen.Count>=4096) return false;
            string hash=Identity.Hash($"{ha1}:{nonce}:{nc}:{cn}:auth:{Identity.Hash(req.Method+":"+uri)}");
            return Matches(Get("response").ToLowerInvariant(),hash) && c.Seen.Add(cn+":"+count);
        }
    }
}
