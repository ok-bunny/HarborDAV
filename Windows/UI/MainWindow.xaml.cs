using System.ComponentModel;
using System.Net.NetworkInformation;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Shapes;

namespace HarborDAV;

internal sealed class Entry(Share data) {
    public Share Data=data;
    public ShareServer? Server;
    public bool Running=>Server!=null;
    public bool Busy;
    public string UserDraft=data.Username;
    public string PasswordDraft="";
    public List<Mount>? MountDraft;
    public string? MountError;
    public bool HasCredential=>Data.Username==UserDraft && Data.Credential!=null;
    readonly Queue<string> log=new();
    long revision;
    public bool HasLogs { get {lock(log)return log.Count!=0;} }
    public string? ReadLog(ref long seen) {
        lock(log) {
            if(seen==revision)return null;
            seen=revision;
            return string.Join(Environment.NewLine,log);
        }
    }
    public void Log(string message) {
        lock(log) {
            log.Enqueue($"{DateTime.Now:HH:mm:ss}   {message}");
            while(log.Count>200) log.Dequeue();
            revision++;
        }
    }
}

public partial class MainWindow : Window {
    readonly Store store;
    internal readonly List<Entry> Items;
    Entry? current;
    Tray? tray;
    bool filling=true, exiting;
    readonly List<string> addresses=[];
    string? pfx;
    static Visibility VisibleIf(bool b)=>b?Visibility.Visible:Visibility.Collapsed;
    static SolidColorBrush ColorBrush(string hex)=>new((Color)ColorConverter.ConvertFromString(hex));
    Style StyleFor(object key)=>(Style)FindResource(key);
    static string TitleFor(Share s)=>string.IsNullOrWhiteSpace(s.Name)?"未命名共享":s.Name;
    static Brush StatusColor(Entry e)=>ColorBrush(e.Busy?"#F7B65B":e.Running?"#4CDE87":"#8396A8");

    internal MainWindow(Store config) {
        store=config;
        Items=store.Shares.Select(s=>new Entry(s)).ToList();
        InitializeComponent();
        Desktop.DarkCaption(this);
        Tls.ItemsSource=new[]{"关闭（HTTP）","自动生成自签名证书","导入 PKCS #12 证书"};
        SelectEntry(Items.FirstOrDefault());
        Closing+=OnClosing;
        Activated+=(_,_)=>RefreshAddress();
    }
    internal void Launch() {
        tray=new Tray(this);
        RefreshSidebar();
        NetworkChange.NetworkAddressChanged+=NetworkUpdated;
        if(Items.Count==0) Reopen();
        else foreach(var entry in Items.Where(x=>x.Data.ResumeOnLaunch).ToList()) _=Toggle(entry);
    }
    void NetworkUpdated(object? sender,EventArgs args)=>Dispatcher.BeginInvoke(RefreshAddress);
    void RefreshAddress() {
        if(current==null||filling||exiting) return;
        if(current.Running) ShowAddress();
        else {
            filling=true;
            try { RefreshInterfaces(current.Data.Host); } finally {filling=false;}
        }
    }
    internal void Reopen() {
        if(exiting) return;
        Show();
        if(WindowState==WindowState.Minimized)WindowState=WindowState.Normal;
        Activate();
    }
    void OnClosing(object? sender,CancelEventArgs e) {
        if(exiting) return;
        e.Cancel=true;
        if(CommitEdits()) Hide();
    }
    internal async Task Quit() {
        if(exiting || !CommitEdits()) return;
        exiting=true;
        IsEnabled=false;
        NetworkChange.NetworkAddressChanged-=NetworkUpdated;
        tray?.Dispose();
        tray=null;
        while(Items.Any(e=>e.Busy)) await Task.Delay(60);
        foreach(var entry in Items) {
            entry.PasswordDraft="";
            if(entry.Server!=null) try { await entry.Server.DisposeAsync(); } catch { }
        }
        Application.Current.Shutdown();
    }
    internal async Task Toggle(Entry entry) {
        if(entry.Busy||exiting)return;
        try {
            if(!entry.Running) {
                if(current==entry) {
                    if(!CommitEdits())return;
                    if(!ValidPort()) throw new InvalidOperationException("请输入 1 至 65535 之间的端口。");
                    if(string.IsNullOrWhiteSpace(ShareName.Text)) throw new InvalidOperationException("请输入共享名称。");
                }
                if(entry.MountError is string problem) throw new InvalidOperationException(problem);
                if(current==entry && pfx!=null && entry.Data.Tls==TlsMode.Imported)
                    throw new InvalidOperationException("请先完成证书导入。");
                if(entry.Data.Authentication) {
                    if(entry.PasswordDraft.Length>0) SaveCredential(entry);
                    if(!entry.HasCredential) throw new InvalidOperationException("请先为当前用户名保存密码。");
                }
                entry.Data.Validate();
            }
            entry.Busy=true;
            Refresh();
            if(entry.Server!=null) {
                var server=entry.Server;
                try {await server.DisposeAsync();}finally{entry.Server=null;}
                entry.Log("共享已停止");
            } else {
                entry.Server=await Task.Run(()=>ShareServer.StartAsync(entry.Data,store,entry.Log));
                entry.Log("共享已启动");
                if(current==entry) OverviewTab.IsChecked=true;
            }
        } catch(Exception ex) {
            entry.Log(ex.Message);
            if(!exiting) {
                if(entry!=current) SelectEntry(entry);
                SettingsTab.IsChecked=true;
                Error(ex);
            }
        } finally {
            entry.Busy=false;
            if(!exiting) Refresh();
        }
    }
    void Error(Exception error) {
        if(!IsVisible) Reopen();
        MessageBox.Show(this,error.Message,"HarborDAV · 无法完成操作",MessageBoxButton.OK,MessageBoxImage.Warning);
    }
    async void RunClick(object sender,RoutedEventArgs e) {
        if(current is not { } entry) return;
        if(!entry.Running && !SettingsVisible && Missing(entry)!=null) {
            SettingsTab.IsChecked=true;
            Refresh();
            if(entry.MountError!=null)ContentScroll.ScrollToEnd();
            return;
        }
        await Toggle(entry);
    }
    string? Missing(Entry entry) {
        if(!ValidPort())return "检查端口";
        if(string.IsNullOrWhiteSpace(ShareName.Text))return "填写共享名";
        if(entry.MountError!=null)return "检查附加目录";
        if(entry.Data.Tls==TlsMode.Imported && (pfx!=null||entry.Data.Certificate==null))return "导入证书";
        if(entry.Data.Authentication && (string.IsNullOrWhiteSpace(entry.UserDraft)||
            (!entry.HasCredential && entry.PasswordDraft.Length==0)))return "设置登录凭据";
        return null;
    }
    void TabClick(object sender,RoutedEventArgs args) {
        if(!CommitEdits()) return;
        Refresh();
        if(current?.MountError!=null && SettingsVisible) ContentScroll.ScrollToEnd();
        else ContentScroll.ScrollToTop();
    }
    bool SettingsVisible=>SettingsTab.IsChecked==true;
    bool Editable=>current!=null && !current.Running && !current.Busy;
    void SelectEntry(Entry? entry,bool flush=true) {
        if(flush && current!=null && Items.Contains(current) && !CommitEdits())return;
        current=entry;
        filling=true;
        try {
            OverviewTab.IsChecked=true;
            pfx=null;
            CertPassword.Clear();
            LoginPassword.Clear();
            if(entry!=null) {
                var s=entry.Data;
                ShareName.Text=s.Name;
                RefreshInterfaces(s.Host);
                Port.Text=s.Port.ToString();
                Resume.IsChecked=s.ResumeOnLaunch;
                Tls.SelectedIndex=(int)s.Tls;
                ReadOnly.IsChecked=s.ReadOnly;
                RequireLogin.IsChecked=s.Authentication;
                Basic.IsChecked=!s.Digest;
                Digest.IsChecked=s.Digest;
                LoginName.Text=entry.UserDraft;
                LoginPassword.Password=entry.PasswordDraft;
            }
        } finally { filling=false; }
        Refresh();
        ContentScroll.ScrollToTop();
    }
    void RefreshInterfaces(string chosen) {
        var available=Networks.List().ToList();
        available.Insert(0,new("仅本机 · 127.0.0.1","127.0.0.1",0));
        available.Insert(0,new("所有网络接口","0.0.0.0",0));
        if(available.All(x=>x.IP!=chosen)) available.Add(new(chosen+"（当前不可用）",chosen,0));
        addresses.Clear();
        addresses.AddRange(available.Select(i=>i.IP));
        Host.ItemsSource=available.Select(i=>i.Label).ToList();
        Host.SelectedIndex=addresses.IndexOf(chosen);
    }
    void Refresh() {
        RefreshSidebar();
        Empty.Visibility=VisibleIf(current==null);
        Workspace.Visibility=VisibleIf(current!=null);
        if(current==null)return;
        Share s=current.Data;
        StateDot.Fill=StatusColor(current);
        StateLabel.Text=current.Busy?(current.Running?"停止中":"启动中"):(current.Running?"运行中":"已停止");
        LogsButton.Visibility=VisibleIf(current.HasLogs);
        Overview.Visibility=VisibleIf(!SettingsVisible);
        Settings.Visibility=VisibleIf(SettingsVisible);
        Settings.IsEnabled=Editable;
        ConnectionPanel.Visibility=VisibleIf(current.Running);
        if(current.Running) ShowAddress();
        ReadSymbol.Text=s.ReadOnly?"\uE890":"\uE70F";
        AuthSymbol.Text=s.Authentication?"\uE72E":"\uE785";
        ReadStatus.Text=s.ReadOnly?"只读访问":"允许读写";
        AuthStatus.Text=s.Authentication?(s.Digest?"Digest 登录":"Basic 登录"):"无需登录";
        RootPath.Text=s.Folder;RootPath.ToolTip=s.Folder;
        RefreshFields();
        RenderMounts();
    }
    void ShowAddress() {
        if(current==null)return;
        var address=current.Data.Address;
        if(Address.Text==address) return;
        Address.Text=address; Address.ToolTip=address;
        SmallQR.Source=MakeQR(address);
    }
    void RefreshFields() {
        if(current==null)return;
        var s=current.Data;
        ShareTitle.Text=string.IsNullOrWhiteSpace(ShareName.Text)?"未命名共享":ShareName.Text;
        ShareTitle.ToolTip=ShareTitle.Text;
        PortHint.Visibility=VisibleIf(!ValidPort());
        TlsHint.Visibility=VisibleIf(s.Tls==TlsMode.Generated);
        ImportPanel.Visibility=VisibleIf(s.Tls==TlsMode.Imported);
        CertLabel.Text=pfx!=null?System.IO.Path.GetFileName(pfx):s.Certificate==null?"尚未导入证书":"已导入证书";
        CertEntry.Visibility=VisibleIf(pfx!=null);
        ReadHint.Text=s.ReadOnly?"客户端可以浏览和下载文件。":"客户端可以添加、修改和删除文件。";
        LoginOptions.Visibility=VisibleIf(s.Authentication);
        LoginHint.Visibility=VisibleIf(!s.Authentication);
        BasicHint.Visibility=VisibleIf(!s.Digest&&s.Tls==TlsMode.Off);
        LoginPassword.IsEnabled=!string.IsNullOrWhiteSpace(current.UserDraft);
        SavePassword.IsEnabled=current.PasswordDraft.Length>0 && LoginPassword.IsEnabled;
        PasswordState.Text=current.PasswordDraft.Length>0?"启动共享时会自动保存。":current.HasCredential?"已设置，输入可更换":"请为当前用户名设置密码";
        MountHint.Text=current.MountError??"名称会成为连接地址中的路径。";
        MountHint.Foreground=current.MountError!=null?PortHint.Foreground:(Brush)FindResource("Muted");
        string? missing=Missing(current);
        RunButton.Style=StyleFor(current.Running?typeof(Button):"Primary");
        RunButton.IsEnabled=!current.Busy && (current.Running||!SettingsVisible||missing==null);
        RunSymbol.Text=current.Running?"\uE71A":missing==null?"\uE768":"\uE713";
        RunText.Text=current.Busy?StateLabel.Text:current.Running?"停止共享":(!SettingsVisible?missing:null)??"启动共享";
    }
    void RefreshSidebar() {
        while(ShareRows.Children.Count>Items.Count) ShareRows.Children.RemoveAt(ShareRows.Children.Count-1);
        int running=Items.Count(i=>i.Running);
        tray?.Status(running);
        ShareCount.Text=Items.Count.ToString();
        RunningCount.Visibility=VisibleIf(running>0&&Items.Count>1);
        RunningCount.Text=$"{running} 个共享运行中";
        RemoveShare.Visibility=VisibleIf(Editable);
        for(int index=0;index<Items.Count;index++) {
            var entry=Items[index];
            var s=entry.Data;
            bool selected=entry==current;
            var key=(entry,s.Name,s.Port,s.Scheme,selected,entry.Running,entry.Busy);
            if(index<ShareRows.Children.Count) {
                if(ShareRows.Children[index] is Button rowButton && key.Equals(rowButton.Tag)) continue;
                ShareRows.Children.RemoveAt(index);
            }
            var row=new DockPanel();
            var dot=new Ellipse{Width=6,Height=6,Fill=StatusColor(entry),Margin=new Thickness(4,0,0,0)};
            DockPanel.SetDock(dot,Dock.Right);row.Children.Add(dot);
            var glyph=new TextBlock{Style=StyleFor("Glyph"),Text="\uE8B7",Foreground=(Brush)FindResource(selected?"Accent":"Muted"),FontSize=17,Margin=new Thickness(4,0,12,0)};
            row.Children.Add(glyph);
            var titles=new StackPanel();
            titles.Children.Add(new TextBlock {Text=TitleFor(s),FontWeight=selected?FontWeights.SemiBold:FontWeights.Normal,TextTrimming=TextTrimming.CharacterEllipsis});
            titles.Children.Add(new TextBlock {Text=$"{s.Scheme.ToUpperInvariant()} · {s.Port}",Style=StyleFor("Caption"),FontSize=11,Margin=new Thickness(0,2,0,0)});
            row.Children.Add(titles);
            var button=new Button {Content=row,Tag=key,HorizontalContentAlignment=HorizontalAlignment.Stretch,
                Background=selected?ColorBrush("#B1243144"):Brushes.Transparent,BorderBrush=selected?(Brush)FindResource("Rim"):Brushes.Transparent,
                Margin=new Thickness(0,1,0,2),Padding=new Thickness(10,8,10,8),ToolTip=s.Folder};
            button.Click+=(_,_)=>{if(entry!=current)SelectEntry(entry);};
            var menu=new ContextMenu();
            var reveal=new MenuItem{Header="在文件资源管理器中打开"};
            reveal.Click+=(_,_)=>Open(s.Folder);
            menu.Items.Add(reveal);
            if(!entry.Busy&&!entry.Running) {
                var remove=new MenuItem{Header="移除共享…"};
                remove.Click+=(_,_)=>Remove(entry);
                menu.Items.Add(remove);
            }
            button.ContextMenu=menu;
            ShareRows.Children.Insert(index,button);
        }
    }
    void RenderMounts() {
        if(current==null) return;
        var s=current.Data;
        bool edit=SettingsVisible&&Editable;
        var visible=edit?current.MountDraft??s.Mounts:s.Mounts;
        MountPanel.Visibility=VisibleIf(edit||visible.Count>0);
        MountHint.Visibility=MountAdd.Visibility=VisibleIf(edit);
        MountTitle.Text=visible.Count>0?$"附加目录（{visible.Count}）":"附加目录";
        MountRows.Children.Clear();
        for(int i=0;i<visible.Count;i++) {
            int index=i;
            var m=visible[index];
            var line=new DockPanel{Margin=new Thickness(0,9,0,0)};
            var action=new Button{Style=StyleFor("IconButton"),Margin=new Thickness(8,0,0,0),VerticalAlignment=VerticalAlignment.Center};
            DockPanel.SetDock(action,Dock.Right);
            if(edit) {
                action.Content="\uE738";action.ToolTip="移除附加目录";
                action.Click+=(_,_)=>EditMounts(list=>list.RemoveAt(index),true);
            } else if(current.Running) {
                action.Content="\uE8C8"; action.ToolTip="复制附加目录地址";
                action.Click+=async(_,_)=>await Copy(s.Address+Uri.EscapeDataString(m.Name)+"/",action);
            } else action.Visibility=Visibility.Collapsed;
            line.Children.Add(action);
            var left=new StackPanel();
            if(edit) {
                var input=new TextBox{Text=m.Name,MaxLength=255};
                input.TextChanged+=(_,_)=>EditMounts(list=>list[index]=list[index] with{Name=input.Text},false);
                input.LostFocus+=CommitOnBlur;
                var name=new DockPanel();
                name.Children.Add(new TextBlock{Text="/",Margin=new Thickness(0,0,6,0)});
                name.Children.Add(input);left.Children.Add(name);
            } else left.Children.Add(new TextBlock{Text="/"+m.Name+"/",FontFamily=new FontFamily("Cascadia Mono, Consolas"),FontWeight=FontWeights.SemiBold,TextTrimming=TextTrimming.CharacterEllipsis});
            left.Children.Add(new TextBlock{Text=m.Folder,Style=StyleFor("Caption"),Margin=new Thickness(0,3,0,0),ToolTip=m.Folder,TextTrimming=TextTrimming.CharacterEllipsis});
            line.Children.Add(left);
            MountRows.Children.Add(line);
        }
    }
}
