using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace HarborDAV;

internal static partial class Checks {
    // Pumping the dispatcher also delivers Startup. Never activate the real app,
    // acquire its single-instance mutex or load the user's store in a UI test.
    sealed class LayoutApplication : App {
        protected override void OnStartup(StartupEventArgs e) { }
    }
    static void Pump(Task task) {
        var frame=new DispatcherFrame();
        var queue=Dispatcher.CurrentDispatcher;
        _=task.ContinueWith(_=>queue.BeginInvoke(()=>frame.Continue=false));
        Dispatcher.PushFrame(frame);
        task.GetAwaiter().GetResult();
    }
    static partial void Layout(string output) {
        var app=new LayoutApplication();
        app.InitializeComponent();
        SynchronizationContext.SetSynchronizationContext(new DispatcherSynchronizationContext(app.Dispatcher));
        var temp=Directory.CreateTempSubdirectory("HarborUI-");
        Directory.CreateDirectory(output);
        try {
            var store=new Store(temp.CreateSubdirectory("config").FullName);
            MainWindow Show() {
                var w=new MainWindow(store) {WindowStartupLocation=WindowStartupLocation.Manual,ShowInTaskbar=false,ShowActivated=false,Left=-12000,Top=-12000};
                w.Show();
                w.UpdateLayout();
                return w;
            }
            void Save(MainWindow w,string name) {
                w.UpdateLayout();
                var root=w.CanvasRoot;
                var pic=new RenderTargetBitmap((int)root.ActualWidth,(int)root.ActualHeight,96,96,PixelFormats.Pbgra32);
                pic.Render(root);
                var png=new PngBitmapEncoder();
                png.Frames.Add(BitmapFrame.Create(pic));
                using var file=File.Create(Path.Combine(output,name+".png"));
                png.Save(file);
            }
            var first=Show();
            Save(first,"welcome");
            first.Hide();
            var share=new Share {Name="家庭资料库",Host="127.0.0.1",Port=Port(),Folder=temp.CreateSubdirectory("Media").FullName,
                Authentication=true,Username="example",Mounts=[new Mount("archive",temp.CreateSubdirectory("Archive").FullName)]};
            share=share with {Credential=Identity.Credentials(share.Id,share.Username,Guid.NewGuid().ToString("N"))};
            store.Save([share,new Share{Name="项目文档",Folder=temp.CreateSubdirectory("Documents").FullName,Port=8788},
                new Share{Name="影像备份",Folder=temp.CreateSubdirectory("Photos").FullName,Port=8789}]);
            var w=Show();
            void Sanitize() {
                w.RootPath.Text=@"D:\Media";
                foreach (var line in w.MountRows.Children.OfType<DockPanel>()) {
                    var labels=line.Children.OfType<StackPanel>().Single();
                    labels.Children.OfType<TextBlock>().Last().Text=@"E:\Archive";
                }
            }
            var active=w.Items.First();
            Pump(w.Toggle(active));
            Assert(active.Running && w.Address.Text==share.Address && w.SmallQR.Source!=null,"overview");
            Sanitize();
            Save(w,"overview");
            w.Width=751;w.Height=550;
            Save(w,"compact");
            Pump(w.Toggle(active));
            Assert(!active.Running,"stop");
            w.Width=944;w.Height=826;
            w.SettingsTab.IsChecked=true;
            w.SettingsTab.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
            Sanitize();
            Save(w,"settings");
            w.ShareName.Text="测试资料";
            w.Port.Text="99999";
            Assert(active.Data.Port==share.Port && !w.RunButton.IsEnabled,"invalid port persisted");
            w.Port.Text="19003";
            w.Port.RaiseEvent(new RoutedEventArgs(UIElement.LostFocusEvent));
            Assert(active.Data.Port==19003&&new Store(store.Root).Shares[0].Name=="测试资料","valid settings");
            w.ContentScroll.ScrollToEnd();
            Save(w,"settings-bottom");
            EditChecks(w,store,active);
            w.Hide();
            Console.WriteLine("PASS WPF startup, overview, QR, stop/start, settings, persistence, invalid port, compact window");
        } finally { app.Shutdown();temp.Delete(true); }
    }
}
