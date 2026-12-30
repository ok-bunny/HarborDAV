using System.Net.Http;
using System.Windows;
using System.Windows.Controls;

namespace HarborDAV;

internal static partial class Checks {
    sealed class SlowBody : HttpContent {
        public readonly TaskCompletionSource Started=new(TaskCreationOptions.RunContinuationsAsynchronously);
        public readonly TaskCompletionSource Continue=new(TaskCreationOptions.RunContinuationsAsynchronously);
        protected override bool TryComputeLength(out long length) { length=8192;return true; }
        protected override async Task SerializeToStreamAsync(Stream stream,TransportContext? context) {
            await stream.WriteAsync(new byte[4096]);
            await stream.FlushAsync();
            Started.TrySetResult();
            await Continue.Task.WaitAsync(TimeSpan.FromSeconds(15));
            await stream.WriteAsync(new byte[4096]);
        }
    }

    static async Task Consistency(HttpClient http,Share share,Store store) {
        var disk=share.Folder;
        string PathOf(string name)=>Path.Combine(disk,name);
        void Write(string name,string text)=>File.WriteAllText(PathOf(name),text);
        string Contents(string name)=>File.ReadAllText(PathOf(name));
        async Task<string> Request(string method,string path,int status,string? dest=null,string? body=null) {
            using var request=new HttpRequestMessage(new HttpMethod(method),path);
            if(dest!=null) request.Headers.Add("Destination",share.Address+dest);
            if(body!=null) request.Content=new StringContent(body);
            using var r=await http.SendAsync(request);
            Assert((int)r.StatusCode==status,$"{method} {path} returned {(int)r.StatusCode}, expected {status}");
            return await r.Content.ReadAsStringAsync();
        }
        void NoDebris()=>Assert(!Directory.EnumerateFileSystemEntries(disk,".harbordav-*").Any(),"staging file left behind");

        Write("source.txt","new");
        Write("readonly.txt","original");
        var marker=Directory.CreateDirectory(PathOf("previous")).FullName;
        Directory.CreateDirectory(PathOf("incoming"));
        Write("previous/keep.txt","keep");
        Write("incoming/data.txt","new child");
        File.SetAttributes(PathOf("readonly.txt"),FileAttributes.ReadOnly);
        File.SetAttributes(Path.Combine(marker,"keep.txt"),FileAttributes.ReadOnly);
        try {
            foreach(var method in new[]{"MOVE","COPY"}) {
                await Request(method,"source.txt",403,"readonly.txt");
                await Request(method,"incoming/",403,"previous/");
                Assert(Contents("source.txt")=="new"&&Contents("readonly.txt")=="original","read-only file changed");
                Assert(Contents("previous/keep.txt")=="keep"&&Contents("incoming/data.txt")=="new child","directory changed");
            }
            await Request("DELETE","previous/",403);
            NoDebris();
        } finally {
            File.SetAttributes(PathOf("readonly.txt"),FileAttributes.Normal);
            File.SetAttributes(PathOf("previous/keep.txt"),FileAttributes.Normal);
        }

        await Request("MOVE","source.txt",204,"Source.txt");
        Assert(Directory.GetFiles(disk).Select(Path.GetFileName).Contains("Source.txt"),"case-only file rename");
        await Request("MOVE","incoming/",204,"Incoming/");
        Assert(Directory.GetDirectories(disk).Select(Path.GetFileName).Contains("Incoming"),"case-only directory rename");
        await Request("MOVE","Incoming/",204,"previous/");
        Assert(Contents("previous/data.txt")=="new child","normal overwrite");
        Write("hidden.txt","old");
        File.SetAttributes(PathOf("hidden.txt"),FileAttributes.Hidden);
        await Request("COPY","hidden.txt",201,"also-hidden.txt");
        await Request("PUT","hidden.txt",204,body:"updated");
        Assert(new[]{"hidden.txt","also-hidden.txt"}.All(n=>File.GetAttributes(PathOf(n)).HasFlag(FileAttributes.Hidden)), "lost hidden attribute");
        Assert(!(await Request("GET","/",200)).Contains("hidden.txt"),"hidden file shown");
        Assert((await Request("GET","/?showHidden=1",200)).Contains("also-hidden.txt"),"hidden toggle");
        Console.WriteLine("PASS read-only replacement, protected child, normal overwrite, case-only rename and hidden flags");

        string Patch(string label,string year)=>"<D:propertyupdate xmlns:D='DAV:' xmlns:m='urn:schemas-microsoft-com:' xmlns:c='urn:example'><D:set><D:prop><m:Win32LastModifiedTime>"+year+"-01-03T00:00:00Z</m:Win32LastModifiedTime><c:label>"+label+"</c:label></D:prop></D:set></D:propertyupdate>";
        Write("meta.txt","original");
        Write("target.txt","prior target");
        await Request("PROPPATCH","meta.txt",207,body:Patch("OriginalTag","2020"));
        string props=Path.Combine(store.State(share.Id),"properties.json");
        var saved=File.ReadAllBytes(props);
        using(var held=new FileStream(props,FileMode.Open,FileAccess.Read,FileShare.Read)) {
            await Request("PROPPATCH","meta.txt",403,body:Patch("UnexpectedTag","2023"));
            Assert(File.GetLastWriteTimeUtc(PathOf("meta.txt")).Year==2020,"failed patch changed time");
            await Request("COPY","meta.txt",403,"target.txt");
            await Request("MOVE","meta.txt",403,"target.txt");
            await Request("DELETE","meta.txt",403);
            Assert(Contents("target.txt")=="prior target"&&Contents("meta.txt")=="original","rollback failed");
            Assert((await Request("PROPFIND","meta.txt",207)).Contains("OriginalTag"),"failed patch changed live state");
            Assert(saved.SequenceEqual(File.ReadAllBytes(props)),"failed patch changed persisted state");
            NoDebris();
        }
        await Request("DELETE","meta.txt",204);
        await Request("PUT","meta.txt",201,body:"recreated");
        Assert(!(await Request("PROPFIND","meta.txt",207)).Contains("OriginalTag") && !File.ReadAllText(props).Contains("OriginalTag"),"stale properties");
        Console.WriteLine("PASS busy metadata rollback for PATCH/COPY/MOVE/DELETE, clean new file at same path");

        using var slow=new SlowBody();
        var upload=http.PutAsync("parallel.txt",slow);
        try {
            await slow.Started.Task.WaitAsync(TimeSpan.FromSeconds(5));
            for(int i=0;i<100 && !Directory.GetFiles(disk,".harbordav-*").Any();i++) await Task.Delay(20);
            Assert(Directory.GetFiles(disk,".harbordav-*").Any(),"upload did not enter staging");
            await Request("PROPFIND","/"+Uri.EscapeDataString(share.Mounts[0].Name)+"/",207).WaitAsync(TimeSpan.FromSeconds(4));
            await Request("PUT","parallel.txt",201,body:"finished first").WaitAsync(TimeSpan.FromSeconds(4));
        } finally { slow.Continue.TrySetResult(); }
        using var stale=await upload;
        Assert((int)stale.StatusCode==412 && Contents("parallel.txt")=="finished first","late upload clobbered a newer file");
        NoDebris();
        Console.WriteLine("PASS concurrent PROPFIND and write during paused upload, late commit rejected");
    }

    static void EditChecks(MainWindow window,Store store,Entry active) {
        var root=store.Root;
        Share Reload()=>new Store(root).Shares.Single(s=>s.Id==active.Data.Id);
        var previous=Reload();
        var untouched=window.ShareRows.Children[1];
        window.LoginName.Text="other";
        Assert(!window.RunButton.IsEnabled&&Reload().Credential==previous.Credential,"new login used prior password");
        window.LoginName.Text=previous.Username;
        Assert(window.RunButton.IsEnabled&&Reload().Credential==previous.Credential,"credential not retained");
        window.LoginName.Text="new-user";
        window.LoginPassword.Password=Guid.NewGuid().ToString("N");
        window.SavePassword.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Assert(Reload().Username=="new-user"&&Reload().Credential!=previous.Credential,"new credentials not paired");
        var line=(DockPanel)window.MountRows.Children[0];
        var field=(TextBox)((DockPanel)line.Children.OfType<StackPanel>().Single().Children[0]).Children[1];
        void LoseFocus(TextBox input)=>input.RaiseEvent(new RoutedEventArgs(UIElement.LostFocusEvent));
        var existing=Directory.CreateDirectory(Path.Combine(active.Data.Folder,"Existing")).Name;
        foreach (string invalid in new[]{""," invalid","bad/name",existing}) {
            field.Text=invalid;
            LoseFocus(field);
            Assert(!window.RunButton.IsEnabled&&Reload().Mounts.Single().Name=="archive","invalid mount saved");
        }
        field.Text="media";
        Assert(Reload().Mounts.Single().Name=="archive","saved intermediate input");
        LoseFocus(field);
        Assert(window.RunButton.IsEnabled&&Reload().Mounts.Single().Name=="media","valid mount did not commit");
        window.ShareName.Text="changed";
        Assert(Reload().Name==previous.Name,"premature disk write");
        LoseFocus(window.ShareName);
        Assert(Reload().Name=="changed" && ReferenceEquals(untouched,window.ShareRows.Children[1]),"unrelated sidebar rebuilt");
        long seen=-1;
        active.Log("test");
        Assert(active.ReadLog(ref seen)!=null && active.ReadLog(ref seen)==null,"unchanged log refreshed");
        Directory.CreateDirectory(store.State(active.Data.Id));
        string occupied=Path.Combine(store.State(active.Data.Id),"fixture.tmp");
        using var keep=new FileStream(occupied,FileMode.CreateNew,FileAccess.ReadWrite,FileShare.None);
        Assert(window.RemoveConfirmed(active)!=null,"missing cleanup notice");
        Assert(!window.Items.Contains(active)&&!new Store(root).Shares.Any(s=>s.Id==active.Data.Id)&&window.ShareRows.Children.Count==2,"deleted share still displayed");
        Assert(Directory.Exists(active.Data.Folder),"shared folder was deleted");
        Console.WriteLine("PASS credential editing, alias validation, batched saves, sidebar reuse, log revisions and removal with a busy file");
    }
}
