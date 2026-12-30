using System.Net.Http;
using System.Net.Sockets;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Xml.Linq;

namespace HarborDAV;

internal static partial class Checks {
    static partial void Layout(string output);
    [STAThread] public static int Main(string[] args) {
        try {
            _=Assets.Grain;
            if(args.Length>0 && args[0]=="layout") { Layout(args[1]); return 0; }
            Run(args).GetAwaiter().GetResult();
            return 0;
        } catch(Exception e) { Console.Error.WriteLine(e); return 1; }
    }
    static void Assert(bool cond,string what) { if(!cond) throw new Exception(what); }
    static int Port() {
        using var tcp=new TcpListener(IPAddress.Loopback,0);
        tcp.Start();return ((IPEndPoint)tcp.LocalEndpoint).Port;
    }
    static async Task Run(string[] args) {
        string temp=Directory.CreateTempSubdirectory("HarborTest-").FullName;
        try {
            var store=new Store(Path.Combine(temp,"configuration"));
            string dir=Directory.CreateDirectory(Path.Combine(temp,"main")).FullName;
            string extra=Directory.CreateDirectory(Path.Combine(temp,"media")).FullName;
            File.WriteAllText(Path.Combine(extra,"hello.txt"),"hello");
            File.WriteAllText(Path.Combine(dir,".hidden"),"hidden");
            File.WriteAllText(Path.Combine(dir,"movie.mp4"),"1234567890");
            var s=new Share{Name="家庭资料库",Port=Port(),Host="127.0.0.1",Folder=dir,ReadOnly=false,Mounts=[new("影像 归档",extra)]};
            var second=s with {Id=Guid.NewGuid(),Name="项目文档",Folder=Directory.CreateDirectory(Path.Combine(temp,"second")).FullName,Mounts=[],Port=Port()};
            store.Save([s,second]);
            var loaded=new Store(store.Root);
            Assert(loaded.Shares[0].Mounts.Single().Folder==extra,"storage");
            var start=(Share share)=>ShareServer.StartAsync(share,store,line=>{if(args.FirstOrDefault()=="client")Console.Error.WriteLine(line);});
            using var handler=new HttpClientHandler {UseProxy=false,AllowAutoRedirect=false};
            using var http=new HttpClient(handler){BaseAddress=new Uri(s.Address)};
            async Task<HttpResponseMessage> Send(string method,string path,int expected,string? body=null,params (string,string)[] headers) {
                using var msg=new HttpRequestMessage(new HttpMethod(method),path);
                if(body!=null) msg.Content=new StringContent(body);
                foreach(var pair in headers) msg.Headers.TryAddWithoutValidation(pair.Item1,pair.Item2);
                var reply=await http.SendAsync(msg);
                Assert((int)reply.StatusCode==expected,$"{method} {path} got {reply.StatusCode}, wanted {expected}");
                return reply;
            }
            async Task<string> Text(string path)=>await (await Send("GET",path,200)).Content.ReadAsStringAsync();
            string alias="/"+Uri.EscapeDataString(s.Mounts[0].Name)+"/";
            await using(var server=await start(s)) {
                if(args.Length>0 && args[0]=="web") {
                    var command=new System.Diagnostics.ProcessStartInfo(args[1]){UseShellExecute=false};
                    command.ArgumentList.Add(s.Port.ToString());
                    command.ArgumentList.Add(args[2]);
                    using var test=System.Diagnostics.Process.Start(command)!;
                    await test.WaitForExitAsync();
                    Assert(test.ExitCode==0,"Windows browser test");
                    return;
                }
                if(args.Length>0 && args[0]=="client") {
                    Console.WriteLine(s.Port);
                    Console.Out.Flush();
                    await Task.Delay(25000);
                    return;
                }
                await using (var other=await start(second)) {
                Assert(!(await Text(second.Address)).Contains("id='hd-mounts'"),"unexpected shortcut bar");
                }
                try { await using var dup=await start(second with {Port=s.Port}); throw new Exception("port conflict accepted"); }
                catch(InvalidOperationException) { }
                await Send("HEAD","/",200);
                var html=await Text("/");
                Assert(html.Contains("id='hd-mounts'")&&!html.Contains(".hidden") && !html.Contains(dir),"root or hidden data");
                Assert((await Text("/?C=N;O=D;showHidden=1")).Contains(".hidden"),"showHidden");
                Assert((await Text(alias+"hello.txt"))=="hello" && !(await Text(alias)).Contains("id='hd-mounts'"),"mount");
                await Send("GET","/.harbordav/brand-v1/mark.ico",200);
                Assert((await Send("OPTIONS","/",200)).Headers.Contains("DAV"),"DAV");
                var list=XDocument.Parse(await (await Send("PROPFIND","/",207,null,("Depth","1"))).Content.ReadAsStringAsync());
                Assert(list.Descendants(XName.Get("href","DAV:")).Any(e=>e.Value==alias),"mount listing");
                var part=await Send("GET","/movie.mp4",206,null,("Range","bytes=2-6"));
                Assert(await part.Content.ReadAsStringAsync()=="34567","byte range");
                Console.WriteLine("PASS simultaneous shares, collision, folder index, mounts, hidden files, DAV OPTIONS, PROPFIND, media seeking");
                await Send("MKCOL",alias+"batch/",201);
                string item=alias+"batch/"+Uri.EscapeDataString("年报 #1 +%.txt");
                var put=await Send("PUT",item,201,"first",("If-None-Match","*"));
                await Send("PUT",item,412,"lost",("If-None-Match","*"));
                await Send("PUT",item,204,"second",("If-Match",put.Headers.ETag!.ToString()));
                Assert(await Text(item)=="second","write");
                await Send("PROPPATCH",item,207,"<D:propertyupdate xmlns:D='DAV:' xmlns:t='urn:tests'><D:set><D:prop><t:id>abc</t:id></D:prop></D:set></D:propertyupdate>");
                await Send("COPY",item,201,null,("Destination",s.Address+"copy.txt"));
                await Send("MOVE","copy.txt",201,null,("Destination",s.Address+"moved.txt"));
                Assert((await (await Send("PROPFIND","/moved.txt",207)).Content.ReadAsStringAsync()).Contains("abc"),"custom property");
                var locked=await Send("LOCK","moved.txt",200,"<D:lockinfo xmlns:D='DAV:'><D:lockscope><D:exclusive/></D:lockscope><D:locktype><D:write/></D:locktype></D:lockinfo>");
                var token=locked.Headers.GetValues("Lock-Token").First();
                await Send("DELETE","moved.txt",423);
                await Send("LOCK","moved.txt",200,null,("If","("+token+")"));
                await Send("UNLOCK","moved.txt",204,null,("Lock-Token",token));
                await Send("DELETE","moved.txt",204);
                await Send("DELETE",alias+"batch/",204);
                await Send("DELETE",alias,403);
                await Send("DELETE","/",403);
                await Send("PUT","/NUL.txt",403,"data");
                await Send("PUT","/notes%3Astream",403,"data");
                await Send("GET","/.harbordav-private",403);
                await Send("GET","/bad%2fdata",403);
                Assert(File.ReadAllText(Path.Combine(extra,"hello.txt"))=="hello","unrelated file lost");
                Console.WriteLine("PASS nested upload, Unicode, conditional PUT, PROPPATCH, COPY/MOVE, locks, DELETE, protected paths");
                await Consistency(http,s,store);
            }
            Directory.Move(extra,extra+".offline");
            await using(var server=await start(s with {ReadOnly=true})) {
                Assert((await Text("/")).Contains("hd-mounts"),"offline entry gone");
                await Send("HEAD",alias,404);
                Directory.Move(extra+".offline",extra);
                await Send("GET",alias+"hello.txt",200);
                await Send("PUT","movie.mp4",405,"bad");
                await Send("DELETE","movie.mp4",405);
                await Send("MKCOL","/dir",405);
                Console.WriteLine("PASS offline mount recovery, read-only policies");
            }
            string secret=Guid.NewGuid().ToString("N");
            s=s with {Authentication=true, Username="test", Credential=Identity.Credentials(s.Id,"test",secret)};
            store.Put(s);
            Assert(!File.ReadAllText(Path.Combine(store.Root,"shares.json")).Contains(secret),"exposed credential");
            await using(var server=await start(s)) {
                await Send("GET","/",401);
                string Basic(string pass)=>"Basic "+Convert.ToBase64String(Encoding.UTF8.GetBytes("test:"+pass));
                await Send("GET","/",401,null,("Authorization",Basic("incorrect")));
                await Send("GET","/",200,null,("Authorization",Basic(secret)));
                await Send("GET","/favicon.ico",200);
            }
            var withTls=s with {Digest=true,Tls=TlsMode.Generated};
            var tlsHandler=new HttpClientHandler{UseProxy=false,Credentials=new NetworkCredential("test",secret),
                ServerCertificateCustomValidationCallback=(_,cert,_,_)=>cert!=null&&cert.MatchesHostname("127.0.0.1")};
            using var https=new HttpClient(tlsHandler);
            await using(var server=await start(withTls)) {
                var response=await https.GetAsync(withTls.Address+"movie.mp4");
                Assert(response.StatusCode==HttpStatusCode.OK,"Digest TLS: "+response.StatusCode);
            }
            string pfx=Path.Combine(temp,"fixture.pfx");
            using(var cert=Identity.Certificate(withTls,store.State(s.Id))!) File.WriteAllBytes(pfx,cert.Export(X509ContentType.Pfx,secret));
            await using(var server=await start(withTls with{Tls=TlsMode.Imported,Certificate=Identity.Import(s.Id,pfx,secret)})) {
                Assert((await https.GetAsync(withTls.Address)).IsSuccessStatusCode,"pfx import");
            }
            Console.WriteLine("PASS Basic, rejected login, Digest authentication, HTTPS, persisted self-signed and imported certificates");
            if(args.Length==2 && args[0]=="mapped") {
                var sample=Directory.CreateDirectory(Path.Combine(args[1],"HarborMapped-"+Guid.NewGuid().ToString("N")));
                try {
                    var mapped=new Share{Name="Mapped",Host="127.0.0.1",Port=s.Port,Folder=dir,ReadOnly=false,
                        Mounts=[new("mapped",sample.FullName)]};
                    await using var server=await start(mapped);
                    await Send("MKCOL","mapped/folder/",201);
                    await Send("PUT","mapped/folder/test.txt",201,"mapped drive");
                    Assert(await Text("mapped/folder/test.txt")=="mapped drive","mapped drive read failed");
                    await Send("PROPFIND","mapped/",207,null,("Depth","1"));
                    await Send("DELETE","mapped/folder/",204);
                    Console.WriteLine("PASS mapped folder listing, read, write and cleanup");
                } finally {sample.Delete(true);}
            }
        } finally { Directory.Delete(temp,true); }
    }
}
