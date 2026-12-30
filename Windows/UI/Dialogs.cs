using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Interop;
using System.Windows.Threading;
using QRCoder;
using Windows.ApplicationModel.DataTransfer;

namespace HarborDAV;

public partial class MainWindow {
    static ImageSource MakeQR(string url) {
        using var data=QRCodeGenerator.GenerateQrCode(url,QRCodeGenerator.ECCLevel.M);
        using var code=new PngByteQRCode(data);
        using var stream=new MemoryStream(code.GetGraphic(9));
        var image=new BitmapImage();
        image.BeginInit();
        image.CacheOption=BitmapCacheOption.OnLoad;
        image.StreamSource=stream;
        image.EndInit();
        image.Freeze();
        return image;
    }
    Window Dialog(string title,double width,double height) {
        var result=new Window { Owner=this,Title=title,WindowStartupLocation=WindowStartupLocation.CenterOwner,
            ShowInTaskbar=false,Width=width,Height=height,MinWidth=width,MinHeight=height,Background=Background,
            Foreground=Foreground,FontFamily=FontFamily,FontSize=FontSize,Icon=Icon };
        Desktop.DarkCaption(result);
        result.PreviewKeyDown+=(_,args)=>{if(args.Key==System.Windows.Input.Key.Escape)result.Close();};
        return result;
    }
    void ShowLogs(object sender,RoutedEventArgs args) {
        if(current is not {} item)return;
        var dialog=Dialog(TitleFor(item.Data)+"的活动日志",620,380);
        var root=new DockPanel{Margin=new Thickness(18)};
        var button=new Button{Content="完成",HorizontalAlignment=HorizontalAlignment.Right,IsCancel=true,Margin=new Thickness(0,10,0,0)};
        DockPanel.SetDock(button,Dock.Bottom);
        root.Children.Add(button);
        var text=new TextBox{IsReadOnly=true,TextWrapping=TextWrapping.Wrap,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,
            FontFamily=new FontFamily("Cascadia Mono, Consolas, Microsoft YaHei UI"),VerticalContentAlignment=VerticalAlignment.Top,Padding=new Thickness(12)};
        root.Children.Add(text);
        void Update() {
            string content=string.Join(Environment.NewLine,item.Logs);
            if(text.Text==content)return;
            bool last=text.VerticalOffset+text.ViewportHeight>=text.ExtentHeight-1;
            text.Text=content;
            if(last)text.ScrollToEnd();
        }
        dialog.Content=root;
        var timer=new DispatcherTimer{Interval=TimeSpan.FromSeconds(1)};
        timer.Tick+=(_,_)=>Update();
        Update();
        timer.Start();
        try { dialog.ShowDialog(); } finally {timer.Stop();}
    }
    void ShowCode(object sender,RoutedEventArgs args) {
        var dialog=Dialog("扫码与分享",355,415);
        dialog.ResizeMode=ResizeMode.NoResize;
        var root=new StackPanel{Margin=new Thickness(14,18,14,0)};
        string url=Address.Text;
        var image=new Image {Source=MakeQR(url),Width=220,Height=220};
        RenderOptions.SetBitmapScalingMode(image,BitmapScalingMode.NearestNeighbor);
        root.Children.Add(new Border{Background=Brushes.White,Child=image,Padding=new Thickness(5),CornerRadius=new CornerRadius(11),HorizontalAlignment=HorizontalAlignment.Center});
        root.Children.Add(new TextBlock {Text=url,TextAlignment=TextAlignment.Center,TextWrapping=TextWrapping.Wrap,
            FontFamily=new FontFamily("Consolas"),Margin=new Thickness(0,18,0,17)});
        var button=new Button {Content="系统分享…",Style=StyleFor("Primary"),HorizontalAlignment=HorizontalAlignment.Center};
        root.Children.Add(button);
        dialog.Content=root;
        DataTransferManager? manager=null;
        void ShareData(DataTransferManager manager, DataRequestedEventArgs e) {
            e.Request.Data.Properties.Title="HarborDAV";
            e.Request.Data.SetWebLink(new Uri(url));
            e.Request.Data.SetText(url);
        }
        button.Click+=(_,_)=>{
            try {
                var handle=new WindowInteropHelper(dialog).Handle;
                var interop=DataTransferManager.As<IDataTransferManagerInterop>();
                if(manager==null) {
                    Guid id=new("A5CAEE9B-8708-49D1-8D36-67D25A8DA00C");
                    var ptr=interop.GetForWindow(handle,ref id);
                    try { manager=WinRT.MarshalInterface<DataTransferManager>.FromAbi(ptr); }
                    finally { Marshal.Release(ptr); }
                    manager.DataRequested+=ShareData;
                }
                interop.ShowShareUIForWindow(handle);
            } catch(Exception ex) {MessageBox.Show(dialog,"系统分享不可用，请复制连接地址。\n"+ex.Message,"HarborDAV");}
        };
        try {dialog.ShowDialog();} finally {if(manager!=null)manager.DataRequested-=ShareData;}
    }
    [ComImport,Guid("3A3DCD6C-3EAB-43DC-BCDE-45671CE800C8"),InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IDataTransferManagerInterop {
        IntPtr GetForWindow(IntPtr owner,ref Guid riid);
        void ShowShareUIForWindow(IntPtr owner);
    }
}
