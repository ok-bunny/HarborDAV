using System.Text.RegularExpressions;

namespace HarborDAV;

internal sealed class DavError(int status, string message) : Exception(message) {
    public int Status => status;
}

internal sealed record Node(string Disk,string Url,string Name,bool Root, FileSystemInfo? Listed=null) {
    // Listing snapshots are never used for write preconditions.
    public bool Folder => Listed is null ? Directory.Exists(Disk) : (Listed.Attributes & FileAttributes.Directory)!=0;
    public bool Exists => Listed!=null || File.Exists(Disk) || Folder;
    public string Href => Folder && Url!="/" ? Url+"/" : Url;
    public FileAttributes Attributes => Listed?.Attributes ?? File.GetAttributes(Disk);
    public DateTime Modified => Listed?.LastWriteTimeUtc ?? File.GetLastWriteTimeUtc(Disk);
    public DateTime Created => Listed?.CreationTimeUtc ?? File.GetCreationTimeUtc(Disk);
    public DateTime Accessed => Listed?.LastAccessTimeUtc ?? File.GetLastAccessTimeUtc(Disk);
    public long Length => (Listed as FileInfo ?? new FileInfo(Disk)).Length;
    public static string FileTag(long length,DateTime modified)=>$"\"{length:x}-{modified.Ticks:x}\"";
    public string ETag => Folder ? $"\"d{Modified.Ticks:x}\"" : FileTag(Length,Modified);
    public bool Hidden => Name.StartsWith('.') || (Attributes & FileAttributes.Hidden)!=0;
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
    public static string? MountProblem(string root, IReadOnlyList<Mount> items, bool checkDisk) {
        var seen=new Dictionary<string,string>(CI);
        foreach(var mount in items) {
            string name=mount.Name, dir=Normalize(mount.Folder);
            if (!ValidName(name) || name.StartsWith('.') || name.Trim()!=name)
                return "请填写有效的附加目录名称，首尾不能有空格。";
            if (seen.ContainsKey(name)) return $"附加目录名称「{name}」重复。";
            if (Under(root,dir) || seen.Values.Any(other=>Under(other,dir)||Under(dir,other)))
                return $"附加目录「{name}」与其他目录重叠。";
            seen.Add(name,dir);
            if (!checkDisk) continue;
            string entry=Path.Combine(root,name);
            if ((Directory.Exists(entry) || File.Exists(entry))&&!CI.Equals(entry,dir))
                return $"主目录中已有名为「{name}」的项目。";
        }
        return null;
    }
    public SharePaths(Share share,string privateRoot) {
        root=Normalize(share.Folder);
        SafeRoot(root,privateRoot);
        if (MountProblem(root,share.Mounts,true) is string problem) throw new InvalidDataException(problem);
        foreach(var mount in share.Mounts) {
            string dir=Normalize(mount.Folder);
            SafeRoot(dir,privateRoot,true);
            mounts.Add(mount.Name,dir);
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
            yield return new Node(file.FullName,url,file.Name,mounts.Values.Any(m=>Under(m,file.FullName)),file);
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

    internal static void InspectTree(string path,bool requireWritable) {
        Check(Directory.Exists(path)?new DirectoryInfo(path):new FileInfo(path),true);
        void Check(FileSystemInfo item,bool top=false) {
            var attr=item.Attributes;
            if (attr==(FileAttributes)(-1)) throw new DavError(404,"找不到项目。");
            if ((!top && !ValidName(item.Name)) || (attr&FileAttributes.ReparsePoint)!=0)
                throw new DavError(403,"目录中含受保护的项目。");
            if (requireWritable && (attr&FileAttributes.ReadOnly)!=0)
                throw new DavError(403,"不能覆盖或删除只读项目。");
            if ((attr&FileAttributes.Directory)==0) return;
            foreach(var child in ((DirectoryInfo)item).EnumerateFileSystemInfos()) Check(child);
        }
    }
}
