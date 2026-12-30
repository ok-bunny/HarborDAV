using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;
using WinForms = System.Windows.Forms;

namespace HarborDAV;

public partial class App : Application {
    Mutex? single;
    EventWaitHandle? activate;
    RegisteredWaitHandle? wait;
    bool owns;
    protected override void OnStartup(StartupEventArgs e) {
        base.OnStartup(e);
        single=new Mutex(true,@"Local\HarborDAV.Windows.Main",out owns);
        activate=new EventWaitHandle(false,EventResetMode.AutoReset,@"Local\HarborDAV.Windows.Reopen");
        if(!owns) {activate.Set();Shutdown();return;}
        try {
            var window=new MainWindow(new Store());
            MainWindow=window;
            wait=ThreadPool.RegisterWaitForSingleObject(activate,(_,_)=>Dispatcher.BeginInvoke(window.Reopen),null,-1,false);
            window.Launch();
        } catch(Exception err) {
            MessageBox.Show("无法启动 HarborDAV。已有配置将保留。\n"+err.Message,"HarborDAV",MessageBoxButton.OK,MessageBoxImage.Warning);
            Shutdown(1);
        }
    }
    protected override void OnExit(ExitEventArgs e) {
        wait?.Unregister(null);
        activate?.Dispose();
        if(owns) single?.ReleaseMutex();
        single?.Dispose();
        base.OnExit(e);
    }
}

internal static class Desktop {
    [DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr hwnd,int attribute,ref int data,int size);
    public static void DarkCaption(Window window) {
        window.SourceInitialized+=(_,_)=>{
            int on=1;
            var handle=new WindowInteropHelper(window).Handle;
            DwmSetWindowAttribute(handle,20,ref on,4);
            int caption=0x402F21;
            DwmSetWindowAttribute(handle,35,ref caption,4);
        };
    }
}

internal sealed class Tray : IDisposable {
    readonly WinForms.ContextMenuStrip menu=new();
    readonly System.Drawing.Icon icon;
    readonly WinForms.NotifyIcon tray;
    public Tray(MainWindow window) {
        using var stream=new MemoryStream(Assets.Icon);
        using var source=new System.Drawing.Icon(stream,32,32);
        icon=(System.Drawing.Icon)source.Clone();
        tray=new WinForms.NotifyIcon { Icon=icon,Text="HarborDAV",ContextMenuStrip=menu,Visible=true };
        tray.MouseClick+=(_,args)=>{if(args.Button==WinForms.MouseButtons.Left)window.Reopen();};
        menu.Opening+=(_,e)=>{
            while(menu.Items.Count>0) {
                var previous=menu.Items[0];
                menu.Items.RemoveAt(0);
                previous.Dispose();
            }
            menu.Items.Add("打开 HarborDAV",null,(_,_)=>window.Reopen());
            if(window.Items.Count>0) menu.Items.Add(new WinForms.ToolStripSeparator());
            foreach(var entry in window.Items) {
                string title=entry.Busy?"正在处理":entry.Running?"停止":"启动";
                var action=menu.Items.Add(title+" · "+entry.Data.Name.Replace("&","&&"),null,async(_,_)=>await window.Toggle(entry));
                action.Enabled=!entry.Busy;
            }
            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add("退出 HarborDAV",null,async(_,_)=>await window.Quit());
            e.Cancel=false;
        };
        menu.Items.Add("HarborDAV");
    }
    public void Status(int n)=>tray.Text=n>0?$"HarborDAV · 正在运行 {n} 个共享":"HarborDAV · 共享已停止";
    public void Dispose() {
        tray.Visible=false;
        tray.Dispose();
        menu.Dispose();
        icon.Dispose();
    }
}
