using Microsoft.Win32;
using System.Diagnostics;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;

namespace HarborDAV;

public partial class MainWindow {
    bool ValidPort()=>int.TryParse(Port.Text,NumberStyles.None,CultureInfo.InvariantCulture,out int n) && n is >=1 and <=65535;
    void CommitOnBlur(object sender,RoutedEventArgs e)=>CommitEdits();
    void Changed(object sender,RoutedEventArgs e) {
        if(filling || current==null || !Editable)return;
        if(sender==LoginName) {
            current.UserDraft=LoginName.Text;
            current.PasswordDraft="";
            LoginPassword.Clear();
        }
        if(sender is TextBox) {RefreshFields();return;}
        CommitEdits();
    }
    // Save only completed edits. An incomplete alias never replaces the last
    // working configuration, even if a different field is saved in the meantime.
    bool CommitEdits() {
        if(filling || current==null || !Editable)return true;
        try {
            var old=current.Data;
            var mounts=old.Mounts;
            if(current.MountDraft is { } draft) {
                current.MountError=SharePaths.MountProblem(old.Folder,draft,true);
                if(current.MountError==null) {
                    if(!draft.SequenceEqual(mounts))mounts=draft;
                    current.MountDraft=null;
                }
            }
            var next=old with {
                Name=string.IsNullOrWhiteSpace(ShareName.Text)?old.Name:ShareName.Text,
                Host=Host.SelectedIndex>=0?addresses[Host.SelectedIndex]:old.Host,
                Port=ValidPort()?int.Parse(Port.Text):old.Port,
                Tls=(TlsMode)Math.Max(0,Tls.SelectedIndex), ReadOnly=ReadOnly.IsChecked==true, ResumeOnLaunch=Resume.IsChecked==true,
                Authentication=RequireLogin.IsChecked==true,Digest=Digest.IsChecked==true,Mounts=mounts
            };
            if(old!=next) {
                store.Put(next);
                current.Data=next;
                if(next.Tls!=TlsMode.Imported) {pfx=null;CertPassword.Clear();}
                if(old.Name!=next.Name||old.Port!=next.Port||old.Tls!=next.Tls)RefreshSidebar();
            }
            RefreshFields();
            return true;
        } catch(Exception ex){SelectEntry(current,false);Error(ex);return false;}
    }
    void PasswordChanged(object sender,RoutedEventArgs args) {
        if(filling||current==null)return;
        current.PasswordDraft=LoginPassword.Password;
        RefreshFields();
    }
    void PasswordKey(object sender,KeyEventArgs e) {
        if(e.Key==Key.Enter&&SavePassword.IsEnabled)PersistPassword(sender,e);
    }
    void SaveCredential(Entry item) {
        var s=item.Data;
        var next=s with {Username=item.UserDraft,Credential=Identity.Credentials(s.Id,item.UserDraft,item.PasswordDraft)};
        store.Put(next);item.Data=next;
        item.PasswordDraft="";
        if(current==item) { LoginPassword.Clear(); RefreshFields(); }
    }
    void PersistPassword(object sender,RoutedEventArgs e) {
        if(current==null||!Editable)return;
        try {SaveCredential(current);}
        catch(Exception ex){Error(ex);}
    }
    void ChooseCert(object sender,RoutedEventArgs args) {
        var dialog=new OpenFileDialog {Title="选择 PKCS #12 证书",Filter="PKCS #12 证书|*.pfx;*.p12"};
        if(dialog.ShowDialog(this)!=true)return;
        pfx=dialog.FileName;CertPassword.Clear();RefreshFields();CertPassword.Focus();
    }
    void CancelCert(object sender,RoutedEventArgs args) {pfx=null;CertPassword.Clear();RefreshFields();}
    void ImportCert(object sender,RoutedEventArgs args) {
        if(current==null||!Editable||pfx==null)return;
        try {
            var next=current.Data with{Certificate=Identity.Import(current.Data.Id,pfx,CertPassword.Password)};
            store.Put(next);current.Data=next;
            CancelCert(sender,args);
        } catch(Exception ex){Error(ex);}
    }
    static string FriendlyName(string folder) {
        string value=Path.GetFileName(folder);
        if(value.Length==0) value=new DirectoryInfo(folder).Name.TrimEnd(':','\\');
        return value.Length==0?"共享文件":value;
    }
    string[] PickFolders(string title) {
        var dialog=new OpenFolderDialog{Title=title,Multiselect=true};
        return dialog.ShowDialog(this)==true?dialog.FolderNames:[];
    }
    void AddFolders(object sender,RoutedEventArgs args)=>Add(PickFolders("选择要共享的文件夹"));
    void Add(IEnumerable<string> dirs) {
        try {
            var list=store.Shares.ToList();
            Share? select=null;
            foreach (string raw in dirs) {
                var folder=SharePaths.Normalize(raw);
                SharePaths.SafeRoot(folder,store.Root);
                var existing=list.FirstOrDefault(s=>string.Equals(s.Folder,folder,StringComparison.OrdinalIgnoreCase));
                if(existing!=null) {select??=existing;continue;}
                int port=Enumerable.Range(8787,65536-8787).First(p=>list.All(s=>s.Port!=p));
                var s=new Share{Folder=folder,Name=FriendlyName(folder),Port=port};
                list.Add(s);select??=s;
            }
            if(select==null)return;
            if(list.Count!=Items.Count) {
                store.Save(list);
                Items.AddRange(list.Skip(Items.Count).Select(s=>new Entry(s)));
            }
            SelectEntry(Items.First(item=>item.Data.Id==select.Id));
            ((FrameworkElement)ShareRows.Children[Items.IndexOf(current!)]).BringIntoView();
        } catch(Exception ex){Error(ex);}
    }
    void EditMounts(Action<List<Mount>> edit,bool rebuild) {
        if(!Editable||current==null)return;
        try {
            var items=new List<Mount>(current.MountDraft??current.Data.Mounts);
            edit(items);
            current.MountDraft=items;
            current.MountError=SharePaths.MountProblem(current.Data.Folder,items,false);
            if(rebuild) {CommitEdits();RenderMounts();}
            else RefreshFields();
        }catch(Exception ex){RenderMounts();Error(ex);}
    }
    void AddMounts(object sender,RoutedEventArgs e) {
        var folders=PickFolders("选择添加到本共享的文件夹");
        if(folders.Length==0)return;
        EditMounts(mounts=>{
            foreach(string raw in folders) {
                var folder=SharePaths.Normalize(raw);
                SharePaths.SafeRoot(folder,store.Root);
                if(mounts.Any(m=>m.Folder.Equals(folder,StringComparison.OrdinalIgnoreCase))) continue;
                string label=FriendlyName(folder).TrimStart('.');
                if(!SharePaths.ValidName(label))label="附加目录";
                string name=label;
                for(int n=2;mounts.Any(m=>m.Name.Equals(name,StringComparison.OrdinalIgnoreCase));n++) name=label+"-"+n;
                mounts.Add(new(name,folder));
            }
        },true);
        ContentScroll.ScrollToEnd();
    }
    void RemoveCurrent(object sender,RoutedEventArgs e){if(current!=null) Remove(current);}
    void Remove(Entry entry) {
        if(entry.Running||entry.Busy)return;
        if(MessageBox.Show(this,$"仅移除「{TitleFor(entry.Data)}」的共享设置。文件夹及其中的文件会保留在磁盘上。","移除这个共享？",
            MessageBoxButton.OKCancel,MessageBoxImage.Question,MessageBoxResult.Cancel)!=MessageBoxResult.OK)return;
        try {
            string? warning=RemoveConfirmed(entry);
            if(warning!=null)MessageBox.Show(this,warning,"HarborDAV",MessageBoxButton.OK,MessageBoxImage.Warning);
        } catch(Exception ex) {Error(ex);}
    }
    internal string? RemoveConfirmed(Entry entry) {
        if(entry.Running||entry.Busy) throw new InvalidOperationException("请先停止共享。");
        string? warning=store.Remove(entry.Data);
        entry.PasswordDraft="";
        Items.Remove(entry);
        if(entry==current) SelectEntry(Items.FirstOrDefault(),false);
        else RefreshSidebar();
        return warning;
    }
    void OnKey(object sender,KeyEventArgs args) {
        if(args.Key==Key.O && Keyboard.Modifiers==ModifierKeys.Control) {AddFolders(sender,args);args.Handled=true;}
        if(args.Key==Key.Escape && SettingsVisible) {OverviewTab.IsChecked=true;TabClick(sender,args);args.Handled=true;}
    }
    void OnDragOver(object sender,DragEventArgs e) {
        bool valid=e.Data.GetDataPresent(DataFormats.FileDrop);
        DragHint.Visibility=VisibleIf(valid);
        e.Effects=valid?DragDropEffects.Copy:DragDropEffects.None;
        e.Handled=true;
    }
    void OnDragLeave(object sender,DragEventArgs e)=>DragHint.Visibility=Visibility.Collapsed;
    void OnDrop(object sender,DragEventArgs e) {
        DragHint.Visibility=Visibility.Collapsed;
        if(e.Data.GetData(DataFormats.FileDrop) is string[] files) Add(files.Where(Directory.Exists));
        e.Handled=true;
    }
    void Open(string path) {
        try {Process.Start(new ProcessStartInfo(path){UseShellExecute=true});}
        catch(Exception ex) {Error(ex);}
    }
    void RevealCurrent(object sender,RoutedEventArgs e) {if(current!=null && Directory.Exists(current.Data.Folder))Open(current.Data.Folder);}
    void OpenBrowser(object sender,RoutedEventArgs e) {if(current?.Running==true)Open(Address.Text);}
    async void CopyClick(object sender,RoutedEventArgs e)=>await Copy(Address.Text);
    async Task Copy(string value,Button? icon=null) {
        try {
            Clipboard.SetText(value);
            if(icon==null) CopyText.Text="已复制"; else icon.Content="\uE73E";
            await Task.Delay(1500);
            if(icon==null) CopyText.Text="复制地址"; else icon.Content="\uE8C8";
        }catch(Exception ex) {Error(ex);}
    }
}
