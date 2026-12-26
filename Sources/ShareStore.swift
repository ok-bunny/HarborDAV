import Combine
import Darwin
import Foundation
import Network
import SystemConfiguration

enum TLSMode: String, Codable, CaseIterable { case off, generated, imported }
enum SharePhase { case stopped, starting, running, stopping }

struct Mount: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var folder: String
}

struct Share: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var folder: String
    var port: Int
    var host = "0.0.0.0"
    var readOnly = true
    var authentication = false
    var digestAuth = false
    var username = ""
    var tlsMode: TLSMode = .off
    var resumeOnLaunch = false
    var mounts: [Mount] = []
    fileprivate var basicVerifier: String?
    fileprivate var digestVerifier: String?
    fileprivate var credentialUsername: String?
    fileprivate var importedKeyID: UUID?
    init(name: String, folder: String, port: Int) {
        self.name = name
        self.folder = folder
        self.port = port
    }

    var hasPassword: Bool {
        username == credentialUsername && (digestAuth ? digestVerifier : basicVerifier) != nil
    }
    var hasImportedIdentity: Bool { importedKeyID != nil }
}

struct HarborError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private let privateDirectory: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
private let fm = FileManager.default

private func ensureDirectory(_ url: URL) throws {
    try fm.createDirectory(at: url, withIntermediateDirectories: true, attributes: privateDirectory)
}

private func privateWrite(_ data: Data, to url: URL) throws {
    try data.write(to: url, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

private func certPair(in directory: URL) -> TLSIdentity {
    TLSIdentity(certificate: directory.appendingPathComponent("cert.pem"),
                privateKey: directory.appendingPathComponent("key.pem"))
}

private struct CertificateRecord: Codable {
    var keyID: UUID
    var hosts: [String]
    var generatedAt: Date
}

private func selfSigned(in directory: URL, hosts: [String]) throws -> TLSIdentity {
    let info = directory.appendingPathComponent("generated.json")
    let previous = (try? Data(contentsOf: info)).flatMap { try? JSONDecoder().decode(CertificateRecord.self, from: $0) }
    if let previous, Set(hosts).isSubset(of: previous.hosts),
       Date().timeIntervalSince(previous.generatedAt) < 364 * 86400 {
        let identity = certPair(in: directory.appendingPathComponent(previous.keyID.uuidString))
        if fm.isReadableFile(atPath: identity.certificate.path), fm.isReadableFile(atPath: identity.privateKey.path) {
            return identity
        }
    }
    let record = CertificateRecord(keyID: UUID(), hosts: hosts, generatedAt: Date())
    let target = directory.appendingPathComponent(record.keyID.uuidString)
    do {
        let identity = try Identity.generate(in: target, hosts: hosts)
        try privateWrite(JSONEncoder().encode(record), to: info)
        if let previous { try? fm.removeItem(at: directory.appendingPathComponent(previous.keyID.uuidString)) }
        return identity
    } catch {
        try? fm.removeItem(at: target)
        throw error
    }
}

private func safeFolder(_ url: URL, state: URL, allowOffline: Bool = false) throws -> URL {
    guard url.isFileURL else { throw HarborError("请选择本机文件夹。") }
    let folder = url.standardizedFileURL.resolvingSymlinksInPath()
    // Compare resolved path components on macOS volumes with either case policy.
    let a = folder.pathComponents.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    let b = state.standardizedFileURL.resolvingSymlinksInPath().pathComponents.map { $0.precomposedStringWithCanonicalMapping.lowercased() }
    guard !a.starts(with: b), !b.starts(with: a) else {
        throw HarborError("这个位置包含 HarborDAV 的私有配置，或位于配置目录内。请选择其他文件夹。")
    }
    // Opening the directory in the app lets macOS request folder access before
    // the HTTP worker starts. Metadata checks alone can succeed when listing is denied.
    let failure: Int32
    if let directory = Darwin.opendir(folder.path) {
        failure = faccessat(dirfd(directory), ".", X_OK, 0) == 0 ? 0 : errno
        closedir(directory)
    } else {
        failure = errno
    }
    switch failure {
    case 0:
        return folder
    case ENOENT where allowOffline:
        return folder
    case ENOENT:
        throw HarborError("找不到文件夹「" + folder.path + "」。请确认磁盘已挂载，或重新选择共享目录。")
    case EPERM, EACCES:
        throw HarborError("HarborDAV 无权浏览文件夹「" + folder.path + "」。请在「系统设置 → 隐私与安全性 → 文件与文件夹」中允许 HarborDAV 访问相应位置，或在 App 中重新选择目录。也请确认当前 Mac 账户有权读取此文件夹。")
    case ENOTDIR:
        throw HarborError("共享路径不是文件夹：「" + folder.path + "」。请重新选择目录。")
    default:
        let reason = NSError(domain: NSPOSIXErrorDomain, code: Int(failure)).localizedDescription
        throw HarborError("无法打开文件夹「" + folder.path + "」。" + reason)
    }
}

private struct BrowserSettings: Encodable {
    let shareID: UUID
    let readOnly: Bool
    let grain: Data?
}

private func prepare(_ share: Share, in root: URL, hosts: [String], script: URL) throws -> (URL, URL?, TLSIdentity?) {
    _ = try safeFolder(URL(fileURLWithPath: share.folder), state: root)
    for mount in share.mounts {
        _ = try safeFolder(URL(fileURLWithPath: mount.folder), state: root, allowOffline: true)
    }
    guard (1...65535).contains(share.port) else { throw HarborError("端口须介于 1 和 65535 之间。") }
    let directory = root.appendingPathComponent(share.id.uuidString, isDirectory: true)
    try ensureDirectory(directory)
    let credentialURL = directory.appendingPathComponent("users")
    if share.authentication {
        let verifier = share.digestAuth ? share.digestVerifier : share.basicVerifier
        guard share.hasPassword, let verifier else { throw HarborError("请先为当前用户名保存密码。") }
        try privateWrite(Data((verifier + "\n").utf8), to: credentialURL)
    } else if fm.fileExists(atPath: credentialURL.path) {
        try fm.removeItem(at: credentialURL)
    }

    let identity: TLSIdentity?
    switch share.tlsMode {
    case .off:
        identity = nil
    case .generated:
        identity = try selfSigned(in: directory, hosts: hosts)
    case .imported:
        guard let keyID = share.importedKeyID else { throw HarborError("请先选择并导入 .p12 证书。") }
        identity = certPair(in: directory.appendingPathComponent(keyID.uuidString))
    }

    let web = directory.appendingPathComponent("web", isDirectory: true)
    try ensureDirectory(web)
    let grain = try? Data(contentsOf: script.deletingLastPathComponent().appendingPathComponent("matte-grain.png"))
    let settings = BrowserSettings(shareID: share.id, readOnly: share.readOnly, grain: grain)
    var source = Data("const harborConfig = ".utf8)
    source.append(try JSONEncoder().encode(settings))
    source.append(Data(";\n".utf8))
    source.append(try Data(contentsOf: script))
    try privateWrite(source, to: web.appendingPathComponent("index.js"))
    return (directory, share.authentication ? credentialURL : nil, identity)
}

final class ShareStore: ObservableObject {
    @Published private(set) var shares: [Share] = []
    @Published var selection: UUID?
    @Published var errorMessage: String?
    @Published private(set) var interfaces: [NetworkInterface] = []
    @Published private var phases: [UUID: SharePhase] = [:]
    @Published private var messages: [UUID: [String]] = [:]
    @Published private var passwordDrafts: [UUID: (username: String, password: String)] = [:]
    @Published private var portDrafts: [UUID: String] = [:]
    private let directory: URL
    private let script: URL?
    private let queue = DispatchQueue(label: "local.harbordav.services", qos: .userInitiated)
    private let monitor = NWPathMonitor()
    private var services: [UUID: DAVService] = [:]
    private var writable = true
    private static let logTime: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("HarborDAV", isDirectory: true),
         script: URL? = Bundle.main.url(forResource: "browser", withExtension: "js")) {
        self.directory = directory
        self.script = script
        do {
            try ensureDirectory(directory)
            let config = directory.appendingPathComponent("shares.json")
            if fm.fileExists(atPath: config.path) {
                shares = try JSONDecoder().decode([Share].self, from: Data(contentsOf: config))
                guard Set(shares.map(\.id)).count == shares.count else { throw HarborError("配置含有重复的共享标识。") }
            }
            selection = shares.first?.id
        } catch {
            writable = false
            shares = []
            errorMessage = "无法读取共享配置：" + error.localizedDescription
        }
        refreshInterfaces()
        monitor.pathUpdateHandler = { [weak self] _ in DispatchQueue.main.async { self?.refreshInterfaces() } }
        monitor.start(queue: DispatchQueue(label: "local.harbordav.network"))
    }

    deinit { monitor.cancel() }

    private func save(_ newShares: [Share]) throws {
        guard writable else { throw HarborError("配置读取失败，无法保存。请先检查 " + directory.path) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try privateWrite(encoder.encode(newShares), to: directory.appendingPathComponent("shares.json"))
        shares = newShares
    }

    func phase(_ id: UUID) -> SharePhase { phases[id] ?? .stopped }
    func logs(_ id: UUID) -> [String] { messages[id] ?? [] }
    private var suggestedHost = "127.0.0.1"

    func refreshInterfaces() {
        let available = Identity.interfaces()
        let setup = "Setup:/Network/Global/IPv4"
        let state = "State:/Network/Global/IPv4"
        let patterns = ["Setup:/Network/Service/[^/]+/Interface", "State:/Network/Interface/[^/]+/Link"]
        let settings = SCDynamicStoreCopyMultiple(nil, [setup, state] as CFArray, patterns as CFArray)
            as? [String: [String: Any]] ?? [:]
        let serviceIDs = settings[setup]?["ServiceOrder"] as? [String] ?? []
        let lanTypes = ["Ethernet", "IEEE80211", "IEEE1394", "Bridge", "Bond", "VLAN"]
        let orderedLAN = serviceIDs.compactMap { id -> String? in
            let service = settings["Setup:/Network/Service/\(id)/Interface"]
            guard let type = service?["Type"] as? String, lanTypes.contains(type) else { return nil }
            return service?["DeviceName"] as? String
        }
        let connected = available.filter {
            (settings["State:/Network/Interface/\($0.name)/Link"]?["Active"] as? Bool) != false
        }
        suggestedHost = Self.preferredHost(connected, primary: settings[state]?["PrimaryInterface"] as? String,
                                           orderedLAN: orderedLAN)
        interfaces = available
    }

    static func preferredHost(_ interfaces: [NetworkInterface], primary: String?, orderedLAN: [String]) -> String {
        // The primary route may be a VPN even when Ethernet or Wi-Fi serves the LAN.
        let candidates = interfaces.filter { !$0.address.hasPrefix("127.") && $0.address != "0.0.0.0" }
        func rank(_ interface: NetworkInterface) -> (Int, Int, Int, Int, String, String) {
            let name = interface.name
            let index = orderedLAN.firstIndex(of: name)
            let isEthernet = name.hasPrefix("en") && Int(name.dropFirst(2)) != nil
            let isLAN = index != nil || isEthernet
            return (isLAN ? 0 : 1, interface.address.hasPrefix("169.254.") ? 1 : 0,
                    name == primary ? 0 : 1, index ?? Int.max, name, interface.address)
        }
        return candidates.min { rank($0) < rank($1) }?.address ?? "127.0.0.1"
    }

    func address(_ share: Share) -> URL {
        let host = share.host == "0.0.0.0" ? suggestedHost : share.host
        var components = URLComponents()
        components.scheme = share.tlsMode == .off ? "http" : "https"
        components.host = host
        components.port = (1...65535).contains(share.port) ? share.port : nil
        components.path = "/"
        return components.url ?? URL(fileURLWithPath: "/")
    }

    private func append(_ line: String, for id: UUID) {
        var entries = messages[id] ?? []
        entries.append(Self.logTime.string(from: Date()) + "  " + line)
        if entries.count > 200 { entries.removeFirst(entries.count - 200) }
        messages[id] = entries
    }

    @discardableResult
    func add(_ urls: [URL]) -> [UUID] {
        var next = shares
        var added: [UUID] = []
        do {
            for url in urls {
                let folder = try safeFolder(url, state: directory)
                if let existing = next.first(where: { $0.folder == folder.path }) {
                    selection = existing.id
                    continue
                }
                let ports = Set(next.map(\.port))
                guard let port = (8787...65535).first(where: { !ports.contains($0) }) else {
                    throw HarborError("没有可分配的默认端口。")
                }
                let share = Share(name: folder.lastPathComponent, folder: folder.path, port: port)
                next.append(share)
                added.append(share.id)
            }
            if !added.isEmpty { try save(next); selection = added.first }
            return added
        } catch { errorMessage = error.localizedDescription; return [] }
    }

    private func replace(_ share: Share) throws {
        guard phase(share.id) == .stopped, let index = shares.firstIndex(where: { $0.id == share.id }) else {
            throw HarborError("请先停止这个共享，再修改设置。")
        }
        let usernameChanged = shares[index].username != share.username
        var next = shares
        next[index] = share
        try save(next)
        if usernameChanged { passwordDrafts[share.id] = nil }
    }

    func update(_ share: Share) {
        do { try replace(share) } catch { errorMessage = error.localizedDescription }
    }

    func portText(for share: Share) -> String { portDrafts[share.id] ?? String(share.port) }

    func setPortText(_ text: String, for share: Share) {
        guard phase(share.id) == .stopped else { return }
        portDrafts[share.id] = text == String(share.port) ? nil : text
    }

    static func parsedPort(_ text: String) -> Int? {
        guard let port = Int(text), (1...65535).contains(port) else { return nil }
        return port
    }

    private func applyingPortDraft(to share: Share) throws -> Share {
        guard let draft = portDrafts[share.id] else { return share }
        guard let port = Self.parsedPort(draft) else { throw HarborError("请输入 1 至 65535 之间的端口。") }
        var current = share
        if port != share.port {
            current.port = port
            try replace(current)
        }
        portDrafts[share.id] = nil
        return current
    }

    func finishPortEdit(for id: UUID) {
        guard let draft = portDrafts[id], Self.parsedPort(draft) != nil, phase(id) == .stopped,
              let share = shares.first(where: { $0.id == id }) else { return }
        do { _ = try applyingPortDraft(to: share) } catch { errorMessage = error.localizedDescription }
    }

    func passwordDraft(for share: Share) -> String {
        guard let draft = passwordDrafts[share.id], draft.username == share.username else { return "" }
        return draft.password
    }

    func setPasswordDraft(_ password: String, for share: Share) {
        guard phase(share.id) == .stopped,
              shares.contains(where: { $0.id == share.id && $0.username == share.username }) else { return }
        passwordDrafts[share.id] = password.isEmpty ? nil : (share.username, password)
    }

    @discardableResult
    func setPassword(_ password: String, for id: UUID) throws -> Share {
        guard var share = shares.first(where: { $0.id == id }) else { throw HarborError("找不到该共享。") }
        share.basicVerifier = try Identity.passwordHash(username: share.username, password: password)
        share.digestVerifier = try Identity.digestHash(username: share.username, password: password)
        share.credentialUsername = share.username
        try replace(share)
        passwordDrafts[id] = nil
        return share
    }

    func importCertificate(_ url: URL, password: String, for id: UUID) throws {
        guard phase(id) == .stopped, var share = shares.first(where: { $0.id == id }) else { throw HarborError("请先停止该共享。") }
        let oldID = share.importedKeyID
        let newID = UUID()
        let base = directory.appendingPathComponent(id.uuidString, isDirectory: true)
        let target = base.appendingPathComponent(newID.uuidString, isDirectory: true)
        do {
            _ = try Identity.importPKCS12(url, password: password, in: target)
            share.importedKeyID = newID
            try replace(share)
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
        if let oldID { try? fm.removeItem(at: base.appendingPathComponent(oldID.uuidString)) }
    }

    func remove(_ id: UUID) {
        guard phase(id) == .stopped else { return }
        do {
            try save(shares.filter { $0.id != id })
            passwordDrafts[id] = nil
            portDrafts[id] = nil
            if selection == id { selection = shares.first?.id }
            messages[id] = nil
            let state = directory.appendingPathComponent(id.uuidString)
            if fm.fileExists(atPath: state.path) { try fm.removeItem(at: state) }
        } catch { errorMessage = error.localizedDescription }
    }

    func restoreServices() {
        for share in shares where share.resumeOnLaunch && phase(share.id) == .stopped { toggle(share.id) }
    }

    func toggle(_ id: UUID) {
        switch phase(id) {
        case .starting, .stopping: return
        case .running:
            guard let service = services[id] else { return }
            phases[id] = .stopping
            queue.async {
                service.stop()
                DispatchQueue.main.async {
                    guard self.services[id] === service else { return }
                    self.services.removeValue(forKey: id)
                    self.phases[id] = .stopped
                    self.append("共享已停止", for: id)
                }
            }
        case .stopped:
            guard let existing = shares.first(where: { $0.id == id }) else { return }
            let share: Share
            do {
                let current = try applyingPortDraft(to: existing)
                let draft = passwordDraft(for: current)
                if current.authentication && !draft.isEmpty {
                    share = try setPassword(draft, for: id)
                } else {
                    share = current
                }
            } catch {
                let message = error.localizedDescription
                append(message, for: id)
                errorMessage = existing.name + "：" + message
                return
            }
            phases[id] = .starting
            let service = DAVService()
            services[id] = service
            let hosts = share.host == "0.0.0.0" ? interfaces.map(\.address).sorted() : [share.host]
            queue.async { [self, service] in
                do {
                    guard let script = self.script else { throw HarborError("App 缺少浏览器资源。请重新构建或复制完整 App。") }
                    let (state, credentials, identity) = try prepare(share, in: self.directory, hosts: hosts, script: script)
                    try service.start(share: share, stateDirectory: state, resourceDirectory: script.deletingLastPathComponent(),
                                      credentialsFile: credentials, identity: identity,
                                      onLog: { [weak self, weak service] line in DispatchQueue.main.async {
                        guard let self, let service, self.services[id] === service else { return }
                        self.append(line, for: id)
                    } }, onExit: { [weak self, weak service] reason in DispatchQueue.main.async {
                        guard let self, let service, self.services[id] === service else { return }
                        let unexpected = self.phase(id) != .stopping
                        self.services.removeValue(forKey: id)
                        self.phases[id] = .stopped
                        let message = reason ?? "服务进程已退出"
                        self.append(message, for: id)
                        if unexpected { self.errorMessage = share.name + "：" + message }
                    } })
                    DispatchQueue.main.async {
                        guard self.services[id] === service, self.phase(id) == .starting else { return }
                        self.phases[id] = .running
                        self.append("共享已启动", for: id)
                    }
                } catch {
                    service.stop()
                    let message = error.localizedDescription
                    DispatchQueue.main.async {
                        guard self.services[id] === service else { return }
                        self.services.removeValue(forKey: id)
                        self.phases[id] = .stopped
                        self.append(message, for: id)
                        self.errorMessage = share.name + "：" + message
                    }
                }
            }
        }
    }

    func shutdown() {
        monitor.cancel()
        for id in Array(portDrafts.keys) { finishPortEdit(for: id) }
        passwordDrafts.removeAll()
        let active = Array(services.values)
        queue.sync { active.forEach { $0.stop() } }
        services.removeAll()
    }
}
