using System;
using System.IO;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

static class BrowserCheck {
    [STAThread] static int Main(string[] args) {
        int port=int.Parse(args[0]);
        string address=$"http://127.0.0.1:{port}/";
        string path=Directory.CreateDirectory(args[1]).FullName;
        var profile=Directory.CreateTempSubdirectory("HarborBrowser-");
        int exit=1;
        using var form=new Form {StartPosition=FormStartPosition.Manual,Left=-12000,Top=-12000,ShowInTaskbar=false,ClientSize=new(1050,710)};
        using var web=new WebView2 {Dock=DockStyle.Fill,CreationProperties=new CoreWebView2CreationProperties{UserDataFolder=profile.FullName}};
        form.Controls.Add(web);
        async Task Expect(string expression,string what) {
            for(int i=0;i<60;i++) {
                try {if(await web.ExecuteScriptAsync("Boolean("+expression+")")=="true") return;} catch { }
                await Task.Delay(120);
            }
            throw new Exception(what+" "+await web.ExecuteScriptAsync("document.body?.innerText.slice(0,300)"));
        }
        async Task Picture(string name) {
            using var dest=File.Create(Path.Combine(path,name+".png"));
            await web.CoreWebView2.CapturePreviewAsync(CoreWebView2CapturePreviewImageFormat.Png,dest);
        }
        form.Shown+=async(_,_)=>{
            try {
                await web.EnsureCoreWebView2Async();
                web.CoreWebView2.NavigationStarting+=(_,e)=>{if(!e.Uri.StartsWith(address,StringComparison.Ordinal))e.Cancel=true;};
                web.Source=new Uri(address);
                await Expect("document.querySelector('.hd-library h2')?.textContent==='主目录' && document.querySelector('#hd-mounts a')?.getBoundingClientRect().bottom < document.querySelector('.hd-library').getBoundingClientRect().top","separated root and mounts");
                await Picture("web");
                await web.ExecuteScriptAsync("document.querySelector('#hd-show-hidden').click()");
                await Expect("document.querySelector('table').innerText.includes('.hidden')","visibility");
                await web.ExecuteScriptAsync("document.querySelector('#hd-mounts a').click()");
                await Expect("document.querySelector('h1')?.textContent==='影像 归档' && document.querySelector('.hd-crumb a[rel=up]') && !document.querySelector('#hd-mounts')","mount link");
                await web.ExecuteScriptAsync("document.querySelector('.hd-crumb a[rel=up]').click()");
                await Expect("document.querySelector('#hd-mounts a') && document.querySelector('#hd-show-hidden').checked","return preserving hidden choice");
                await web.ExecuteScriptAsync("""
                    (()=>{const d=new DataTransfer();d.items.add(new File(['readme'],'文字说明.txt'));const el=document.querySelector('#hd-files-input');el.files=d.files;el.dispatchEvent(new Event('change'));})()
                """);
                await Expect("document.querySelector('table').innerText.includes('文字说明.txt') && document.querySelector('#hd-progress-label').innerText.includes('100')","multi-file input or progress failed");
                await web.ExecuteScriptAsync("""
                    (()=>{const d=new DataTransfer(), f=new File(['nested'],'memo.txt'); Object.defineProperty(f,'webkitRelativePath',{value:'目录测试/docs/memo.txt'}); d.items.add(f); const el=document.querySelector('#hd-directory-input'); el.files=d.files;el.dispatchEvent(new Event('change'));})()
                """);
                await Expect("document.querySelector('table').innerText.includes('目录测试')","directory upload");
                form.ClientSize=new(390,844);
                await Expect("innerWidth<=400 && document.documentElement.scrollWidth<=innerWidth","mobile overflow");
                await Picture("web-mobile");
                Console.WriteLine("PASS WebView2: directory shortcuts, parent navigation, hidden choice, file and folder uploads, progress, small viewport");
                exit=0;
            } catch(Exception e) {Console.Error.WriteLine(e);}
            finally {form.Close();}
        };
        Application.Run(form);
        web.Dispose();
        for(int i=0;i<15;i++) {
            try {profile.Delete(true);break;} catch(IOException) {System.Threading.Thread.Sleep(200);} catch(UnauthorizedAccessException){System.Threading.Thread.Sleep(200);}
        }
        return exit;
    }
}
