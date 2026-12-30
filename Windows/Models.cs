global using System;
global using System.IO;
global using System.Linq;
global using System.Collections.Generic;
global using System.Threading;
global using System.Threading.Tasks;
global using System.Text;
global using System.Net;
global using System.Globalization;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace HarborDAV;

internal enum TlsMode { Off, Generated, Imported }
internal sealed record Mount(string Name, string Folder);
internal sealed record Share {
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Name { get; init; } = "";
    public string Folder { get; init; } = "";
    public string Host { get; init; } = "0.0.0.0";
    public int Port { get; init; } = 8787;
    public bool ReadOnly { get; init; } = true;
    public bool Authentication { get; init; }
    public bool Digest { get; init; }
    public string Username { get; init; } = "";
    public string? Credential { get; init; }
    public TlsMode Tls { get; init; }
    public string? Certificate { get; init; }
    public bool ResumeOnLaunch { get; init; }
    public List<Mount> Mounts { get; init; } = [];
    [JsonIgnore] public string Scheme => Tls == TlsMode.Off ? "http" : "https";
    [JsonIgnore] public string Address => $"{Scheme}://{(Host == "0.0.0.0" ? Networks.Preferred : Host)}:{Port}/";
    public void Validate() {
        if (string.IsNullOrWhiteSpace(Name)) throw new InvalidOperationException("请输入共享名称。");
        if (Port is < 1 or > 65535) throw new InvalidOperationException("端口须介于 1 和 65535 之间。");
        if (!IPAddress.TryParse(Host, out var ip) || ip.AddressFamily != AddressFamily.InterNetwork || ip.ToString()!=Host)
            throw new InvalidOperationException("请选择有效的监听地址。");
        if (Authentication && (Credential == null || string.IsNullOrWhiteSpace(Username)))
            throw new InvalidOperationException("请先为当前用户名保存密码。");
        if (Tls == TlsMode.Imported && Certificate == null) throw new InvalidOperationException("请先导入 .p12 或 .pfx 证书。");
    }
}

internal sealed class Store {
    internal string Root { get; }
    private string Config => Path.Combine(Root, "shares.json");
    internal List<Share> Shares { get; private set; }
    internal Store(string? root = null) {
        Root = root ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"HarborDAV");
        Directory.CreateDirectory(Root);
        Shares = File.Exists(Config) ? JsonSerializer.Deserialize<List<Share>>(File.ReadAllBytes(Config))
            ?? throw new InvalidDataException("无法读取共享设置。") : [];
        if (Shares.Select(x => x.Id).Distinct().Count() != Shares.Count) throw new InvalidDataException("共享标识重复。");
    }
    public string State(Guid id) => Path.Combine(Root, id.ToString("N"));
    public void Save(IEnumerable<Share> shares) {
        var next = shares.ToList();
        Write(Config, JsonSerializer.SerializeToUtf8Bytes(next));
        Shares = next;
    }
    public static void Write(string path, byte[] data) {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        string temp = path + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try {
            File.WriteAllBytes(temp, data);
            File.Move(temp, path, true);
        } catch {
            try { File.Delete(temp); } catch(IOException) { } catch(UnauthorizedAccessException) { }
            throw;
        }
    }
    public void Put(Share s) => Save(Shares.Select(old => old.Id == s.Id ? s : old));
    public string? Remove(Share s) {
        Save(Shares.Where(x => x.Id != s.Id));
        try {
            if (Directory.Exists(State(s.Id))) Directory.Delete(State(s.Id),true);
            return null;
        } catch (Exception e) when(e is IOException or UnauthorizedAccessException) {
            return "共享已移除，私有状态文件尚未清理。请在文件解除占用后检查 "+State(s.Id);
        }
    }
}

internal sealed record InterfaceInfo(string Label, string IP, int Rank);
internal static class Networks {
    public static IReadOnlyList<InterfaceInfo> List() {
        List<InterfaceInfo> results = [];
        foreach (var nic in NetworkInterface.GetAllNetworkInterfaces()) {
            if (nic.OperationalStatus != OperationalStatus.Up || nic.NetworkInterfaceType == NetworkInterfaceType.Loopback) continue;
            try {
                var props = nic.GetIPProperties();
                var physical = nic.NetworkInterfaceType is NetworkInterfaceType.Ethernet or NetworkInterfaceType.Wireless80211;
                var virtualNic = new[]{"vpn","hyper-v","tunnel","tap-windows","wireguard","tailscale","wsl","virtualbox"}
                    .Any(name => (nic.Description+" "+nic.Name).Contains(name, StringComparison.OrdinalIgnoreCase));
                int rank = (!physical || virtualNic ? 10 : 0) + (props.GatewayAddresses.Count == 0 ? 2 : 0);
                foreach(var addr in props.UnicastAddresses) {
                    if (addr.Address.AddressFamily!=AddressFamily.InterNetwork || IPAddress.IsLoopback(addr.Address)) continue;
                    string ip=addr.Address.ToString();
                    results.Add(new($"{nic.Name} · {ip}",ip,rank+(ip.StartsWith("169.254.") ? 20 : 0)));
                }
            } catch (NetworkInformationException) { }
        }
        return results.OrderBy(x => x.Rank).ThenBy(x => x.IP).DistinctBy(x => x.IP).ToList();
    }
    public static string Preferred => List().FirstOrDefault()?.IP ?? "127.0.0.1";
}
