using System.Text.RegularExpressions;

namespace HarborDAV;

internal sealed class DavError(int status, string message) : Exception(message) {
    public int Status => status;
}

internal sealed record Node(string Disk,string Url,string Name,bool Root) {
    public bool Folder => Directory.Exists(Disk);
    public bool Exists => File.Exists(Disk) || Folder;
    public string Href => Folder && Url!="/" ? Url+"/" : Url;
    public DateTime Modified => File.GetLastWriteTimeUtc(Disk);
    public string ETag => Folder ? $"\"d{Modified.Ticks:x}\"" : $"\"{new FileInfo(Disk).Length:x}-{Modified.Ticks:x}\"";
    public bool Hidden => Name.StartsWith('.') || (File.GetAttributes(Disk)&FileAttributes.Hidden)!=0;
}

internal sealed class SharePaths {
    static readonly StringComparer CI=StringComparer.OrdinalIgnoreCase;
    static readonly Regex Reserved=new(@"^(CON|AUX|PRN|NUL|CONIN\$|CONOUT\$|COM[0-9¹²³]|LPT[0-9¹²³])(?:\s*\.|$)",RegexOptions.IgnoreCase|RegexOptions.CultureInvariant);
    readonly Dictionary<string,string> mounts=new(CI);
    readonly string root;
    public IReadOnlyDictionary<string,string> Mounts=>mounts;
    public static string Normalize(string path) {
        if (!Path.IsPathFullyQualified(path) || path.StartsWith(@"\\?\") || path.StartsWith(@"\\.\"))
            throw new InvalidDataException("请选择普通的磁盘目录或网络文件夹。");
        return Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
    }
    public static bool Under(string path,string parent) => CI.Equals(path,parent) ||
        path.StartsWith(Path.EndsInDirectorySeparator(parent)?parent:parent+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase);

    public static void SafeRoot(string folder,string privateRoot,bool canBeOffline=false) {
        string dir=Normalize(folder), state=Normalize(privateRoot);
        if (Under(dir,state) || Under(state,dir)) throw new InvalidDataException("该文件夹与应用的私有配置目录重叠。");
        if (!Directory.Exists(dir)) {
            if (canBeOffline && !File.Exists(dir)) return;
            throw new DirectoryNotFoundException("无法访问文件夹，请检查驱动器是否已连接及文件夹权限。");
        }
        CheckAncestors(dir);
        using var entries=Directory.EnumerateFileSystemEntries(dir).GetEnumerator();
        entries.MoveNext();
    }
    static void CheckAncestors(string dir) {
        for(DirectoryInfo? part=new DirectoryInfo(dir);part!=null;part=part.Parent) CheckLink(part.FullName);
    }
    static void CheckLink(string path) {
        try {
            if ((File.GetAttributes(path)&FileAttributes.ReparsePoint)!=0) throw new DavError(403,"不允许访问重解析点。");
        } catch(FileNotFoundException) { } catch(DirectoryNotFoundException) { }
    }
    public static bool ValidName(string value) => value.Length is > 0 and <= 255 &&
        !value.EndsWith(' ') && !value.EndsWith('.') && !value.Any(char.IsControl) &&
        value.IndexOfAny(Path.GetInvalidFileNameChars())<0 && !Reserved.IsMatch(value) &&
        !value.StartsWith(".ht",StringComparison.OrdinalIgnoreCase) && !value.Equals(".DAV",StringComparison.OrdinalIgnoreCase)
        && !value.StartsWith(".davfs.tmp",StringComparison.OrdinalIgnoreCase)
        && !value.StartsWith(".harbordav",StringComparison.OrdinalIgnoreCase) &&
        !value.Equals("System Volume Information",StringComparison.OrdinalIgnoreCase) &&
        !value.Equals("$RECYCLE.BIN",StringComparison.OrdinalIgnoreCase);
    public SharePaths(Share share,string privateRoot) {
        root=Normalize(share.Folder);
        SafeRoot(root,privateRoot);
        foreach(var mount in share.Mounts) {
            string name=mount.Name, dir=Normalize(mount.Folder);
            if (!ValidName(name) || name.StartsWith('.') || name.Trim()!=name || !mounts.TryAdd(name,dir))
                throw new InvalidDataException("附加目录名称重复或含有无效字符。");
            SafeRoot(dir,privateRoot,true);
            if (Under(root,dir) || mounts.Any(x=>!CI.Equals(x.Key,name) && (Under(x.Value,dir)||Under(dir,x.Value))))
                throw new InvalidDataException($"附加目录「{name}」与其他目录重叠。");
            string entry=Path.Combine(root,name);
            if ((Directory.Exists(entry) || File.Exists(entry))&&!CI.Equals(entry,dir))
                throw new InvalidDataException($"主目录中已有名为「{name}」的项目。");
        }
    }
    public static string[] Decode(string raw) {
        if (!raw.StartsWith('/') || raw.Contains('\\')) throw new DavError(400,"地址无效。");
        var parts=raw.Split('/',StringSplitOptions.RemoveEmptyEntries).Select(Uri.UnescapeDataString).ToArray();
        if (parts.Any(n=>!ValidName(n))) throw new DavError(403,"名称不可用。");
        return parts;
    }
    public static string Encode(string[] parts) => "/"+string.Join('/',parts.Select(Uri.EscapeDataString));
    public Node Resolve(string raw) {
        string[] parts=Decode(raw);
        int from=0;
        string dir=root;
        if (parts.Length>0 && mounts.TryGetValue(parts[0],out var mount)) {
            dir=mount; from=1;
        }
        CheckAncestors(dir);
        if(!Directory.Exists(dir)) throw new DavError(404,"目录暂不可用。");
        string path=dir;
        for(int i=from;i<parts.Length;i++) {
            path=Path.Combine(path,parts[i]);
            CheckLink(path);
            // Reject NTFS short-name aliases for existing entries.
            if (parts[i].Contains('~') && (File.Exists(path)||Directory.Exists(path)) &&
                !Directory.EnumerateFileSystemEntries(Path.GetDirectoryName(path)!,parts[i]).Any(x=>CI.Equals(Path.GetFileName(x),parts[i])))
                throw new DavError(403,"请使用完整文件名。");
        }
        if (!Under(Path.GetFullPath(path),dir)) throw new DavError(403,"路径越界。");
        bool protect=parts.Length==from || mounts.Values.Any(m=>Under(m,path));
        return new Node(path,Encode(parts),parts.LastOrDefault()??"共享文件",protect);
    }

    public IEnumerable<Node> Children(Node parent,bool includeMounts) {
        foreach (var file in new DirectoryInfo(parent.Disk).EnumerateFileSystemInfos()) {
            if (!ValidName(file.Name) || (file.Attributes&FileAttributes.ReparsePoint)!=0 ||
                (parent.Url=="/" && mounts.ContainsKey(file.Name))) continue;
            string url=parent.Url.TrimEnd('/')+"/"+Uri.EscapeDataString(file.Name);
            yield return new Node(file.FullName,url,file.Name,mounts.Values.Any(m=>Under(m,file.FullName)));
        }
        if (includeMounts && parent.Url=="/") {
            foreach(var (name,dir) in mounts) {
                if (!Directory.Exists(dir)) continue;
                Node item;
                try { item=Resolve("/"+Uri.EscapeDataString(name)); }
                catch(Exception ex) when(ex is DavError or IOException or UnauthorizedAccessException) {continue;}
                yield return item;
            }
        }
    }

    internal static void InspectTree(string directory) {
        if(!Directory.Exists(directory)) return;
        foreach(var entry in new DirectoryInfo(directory).EnumerateFileSystemInfos()) {
            if (!ValidName(entry.Name) || (entry.Attributes&FileAttributes.ReparsePoint)!=0)
                throw new DavError(403,"目录中含受保护的项目。");
            if (entry is DirectoryInfo) InspectTree(entry.FullName);
        }
    }
}
