import Darwin
import Foundation

private struct DAVError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// The owner's service queue serializes start/stop. Process termination and pipe
// reads arrive on other queues, so only the per-run state below needs a lock.
private final class DAVRun {
    let process = Process()
    let lifetime = Pipe()
    let output = Pipe()
    let logFinished = DispatchGroup()
    private let lock = NSLock()
    private var reportExit = false
    private var ended = false
    private var tail: [String] = []

    func append(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        tail.append(message)
        if tail.count > 6 { tail.removeFirst() }
    }

    var diagnostic: String {
        lock.lock()
        defer { lock.unlock() }
        return tail.joined(separator: "\n")
    }

    func markReady() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !ended, process.isRunning else { return false }
        reportExit = true
        return true
    }

    func markEnded() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        ended = true
        return reportExit
    }

    func stop() {
        lock.lock()
        reportExit = false
        lock.unlock()
        try? lifetime.fileHandleForWriting.close()
        if process.isRunning { process.waitUntilExit() }
    }

    func readLog(_ onLog: @escaping (String) -> Void) {
        logFinished.enter()
        DispatchQueue.global(qos: .utility).async { [self] in
            defer { logFinished.leave() }
            let reader = output.fileHandleForReading
            var pending = Data()
            func publish(_ line: Data) {
                let text = String(decoding: line.prefix(4096), as: UTF8.self)
                if !text.isEmpty { append(text); onLog(text) }
            }
            while true {
                let bytes = reader.availableData
                if bytes.isEmpty { break }
                pending.append(bytes)
                while let end = pending.firstIndex(of: 10) {
                    publish(pending[..<end])
                    pending.removeSubrange(...end)
                }
                if pending.count > 16384 {
                    publish(pending)
                    pending.removeAll(keepingCapacity: true)
                }
            }
            if !pending.isEmpty { publish(pending) }
        }
    }
}

final class DAVService {
    private var current: DAVRun?
    private static let markPath = "/.harbordav/brand-v1/mark"

    // HTTPD runs as an unprivileged, single-process threaded server. The pipe's
    // write end belongs only to this app. EOF also works when the app crashes.
    private static let supervise = """
    umask 077
    exec 3<&0
    /usr/bin/sandbox-exec -f "$2" "$4" -X -f "$1" </dev/null 3<&- &
    server=$!
    ( IFS= read -r unused <&3; kill -TERM "$server" 2>/dev/null ) &
    watcher=$!
    wait "$server"
    result=$?
    kill "$watcher" 2>/dev/null
    wait "$watcher" 2>/dev/null
    /bin/rm -f -- "$3"
    exit "$result"
    """

    func start(share: Share, stateDirectory: URL, resourceDirectory: URL, credentialsFile: URL?, identity: TLSIdentity?,
               onLog: @escaping (String) -> Void, onExit: @escaping (String?) -> Void) throws {
        if current?.process.isRunning == true { throw DAVError("此共享已在运行。") }
        let token = UUID().uuidString
        let bundle = Bundle.main
        let helper: URL
        if bundle.bundleURL.pathExtension == "app" {
            helper = bundle.bundleURL.appendingPathComponent("Contents/Helpers/HarborHTTPD")
        } else if let executable = bundle.executableURL {
            helper = executable.deletingLastPathComponent().appendingPathComponent("HarborHTTPD")
        } else {
            throw DAVError("无法定位 HarborDAV 服务组件。")
        }
        guard FileManager.default.isExecutableFile(atPath: helper.path) else {
            throw DAVError("缺少 HarborHTTPD 服务组件，请重新复制完整应用。")
        }
        let (config, profile) = try makeConfiguration(share, stateDirectory, credentialsFile, identity, token, helper, resourceDirectory)
        let configFile = stateDirectory.appendingPathComponent("httpd.conf")
        let sandboxFile = stateDirectory.appendingPathComponent("httpd.sb")
        try FileManager.default.createDirectory(at: stateDirectory.appendingPathComponent("runtime"),
                                                withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data(config.utf8).write(to: configFile, options: .atomic)
        try Data(profile.utf8).write(to: sandboxFile, options: .atomic)
        let run = DAVRun()
        run.process.executableURL = URL(fileURLWithPath: "/bin/sh")
        run.process.arguments = ["-c", Self.supervise, "HarborDAV", configFile.path, sandboxFile.path,
                                 stateDirectory.appendingPathComponent("runtime/httpd-\(token).pid").path, helper.path]
        run.process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin", "LC_ALL": "C"]
        run.process.currentDirectoryURL = stateDirectory
        run.process.standardInput = run.lifetime
        run.process.standardError = run.output
        run.process.standardOutput = run.output
        run.process.terminationHandler = { [weak run] process in
            guard let run, run.markEnded() else { return }
            _ = run.logFinished.wait(timeout: .now() + 0.3)
            onExit("共享服务意外退出（\(process.terminationStatus)）。\n\(run.diagnostic)")
        }
        try run.process.run()
        run.readLog(onLog)
        current = run

        let localHost = share.host == "0.0.0.0" ? "127.0.0.1" : share.host
        let scheme = identity == nil ? "http" : "https"
        let url = "\(scheme)://\(localHost):\(share.port)/"
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while run.process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            if ownListener(url, token: token, authentication: share.authentication), run.markReady() { return }
            Thread.sleep(forTimeInterval: 0.075)
        }
        stop()
        _ = run.logFinished.wait(timeout: .now() + 0.3)
        throw DAVError("未能启动共享，请检查端口或监听地址。\n\(run.diagnostic)")
    }

    func stop() {
        current?.stop()
        current = nil
    }

    deinit { current?.stop() }

    private func ownListener(_ url: String, token: String, authentication: Bool) -> Bool {
        let probe = Process()
        let result = Pipe()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        // A self-signed identity is valid here. The random response header proves
        // we reached this specific instance rather than a server already on the port.
        probe.arguments = ["-q", "--noproxy", "*", "--insecure", "--silent", "--head",
                           "--max-time", "0.5", "--user-agent", "HarborDAV-Startup", url]
        probe.standardOutput = result
        probe.standardError = FileHandle.nullDevice
        guard (try? probe.run()) != nil else { return false }
        let headers = result.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        let response = String(decoding: headers, as: UTF8.self).lowercased()
        let status = response.split(separator: "\n").first?.split(separator: " ").dropFirst().first
        return probe.terminationStatus == 0 && status == (authentication ? "401" : "200") &&
            response.contains("x-harbordav-instance: " + token.lowercased() + "\r\n")
    }

    private func quoted(_ value: String) throws -> String {
        guard !value.contains("${"), value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DAVError("路径含有服务配置不支持的字符。")
        }
        return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private func physicalURL(_ path: String) throws -> URL {
        guard let resolved = realpath(path, nil) else { throw DAVError("无法解析路径：\(path)") }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved))
    }

    private func shareDirectory(_ path: String, privateDirectory: URL, allowOffline: Bool = false) throws -> URL {
        var isDirectory: ObjCBool = false
        let manager = FileManager.default
        guard path.hasPrefix("/"), path.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw DAVError("共享文件夹路径无效。")
        }
        let input = URL(fileURLWithPath: path, isDirectory: true)
        var ancestor = input
        var missing: [String] = []
        var info = stat()
        // A disconnected volume may have no mount point right now. Resolve the
        // nearest existing ancestor without accepting dangling links in its place.
        while lstat(ancestor.path, &info) != 0 {
            guard allowOffline, errno == ENOENT, ancestor.path != "/" else {
                throw DAVError("无法读取共享文件夹，请确认磁盘已连接且有访问权限。\n\(path)")
            }
            let part = ancestor.lastPathComponent
            guard !part.isEmpty, part != ".", part != ".." else { throw DAVError("共享路径无效。") }
            missing.append(part)
            ancestor.deleteLastPathComponent()
        }
        guard manager.fileExists(atPath: ancestor.path, isDirectory: &isDirectory), isDirectory.boolValue,
              manager.isReadableFile(atPath: ancestor.path), manager.isExecutableFile(atPath: ancestor.path)
        else { throw DAVError("无法访问共享文件夹。\n\(path)") }
        // Foundation standardization can abbreviate /private/tmp to the /tmp
        // symlink. HTTPD deliberately disallows symlinks, including ancestors.
        var root = try physicalURL(ancestor.path)
        for component in missing.reversed() { root.appendPathComponent(component, isDirectory: true) }
        let privateParts = try physicalURL(privateDirectory.path).pathComponents.map { $0.lowercased() }
        let rootParts = root.pathComponents.map { $0.lowercased() }
        guard !privateParts.starts(with: rootParts), !rootParts.starts(with: privateParts) else {
            throw DAVError("共享文件夹与应用的私有配置目录重叠。")
        }
        return root
    }

    private func makeConfiguration(_ share: Share, _ state: URL, _ credentials: URL?,
                                   _ identity: TLSIdentity?, _ token: String, _ helper: URL, _ resources: URL) throws -> (String, String) {
        var ip = in_addr()
        guard inet_pton(AF_INET, share.host, &ip) == 1, (1...65535).contains(share.port) else {
            throw DAVError("监听地址或端口无效。")
        }
        guard share.authentication == (credentials != nil), (share.tlsMode != .off) == (identity != nil) else {
            throw DAVError("账户或证书配置不完整。")
        }
        let root = try shareDirectory(share.folder, privateDirectory: state)
        var modules = ["mpm_worker", "unixd", "authz_core", "log_config", "dir", "mime",
                       "dav", "dav_fs", "allowmethods", "alias", "headers", "setenvif"]
        let useDefaultIcon = !share.mounts.contains { $0.name.caseInsensitiveCompare("favicon.ico") == .orderedSame }
        if useDefaultIcon { modules.append("rewrite") }
        if share.authentication {
            modules += ["authn_core", "authn_file", "authz_user", share.digestAuth ? "auth_digest" : "auth_basic"]
        }
        if !share.mounts.isEmpty { modules += ["filter", "substitute"] }
        if identity != nil { modules += ["socache_shmcb", "ssl"] }
        let loads = modules.map { "LoadModule \($0)_module /usr/libexec/apache2/mod_\($0).so" }.joined(separator: "\n")
        let serverRoot = try quoted(state.path)
        let docRoot = try quoted(root.path)
        var config = """
        ServerRoot \(serverRoot)
        \(loads)
        DefaultRuntimeDir runtime
        ServerName localhost
        Listen \(share.host):\(share.port)
        ServerTokens Prod
        ServerSignature Off
        TraceEnable Off
        PidFile runtime/httpd-\(token).pid
        Mutex default
        ErrorLog /dev/stderr
        LogLevel warn
        SetEnvIf User-Agent "^HarborDAV-Startup$" readiness
        Header always set X-HarborDAV-Instance "\(token)" env=readiness
        Header always set X-Content-Type-Options nosniff
        Header always set Referrer-Policy no-referrer
        Header always set Cache-Control "no-store" "expr=-d %{REQUEST_FILENAME}"
        Header always set Content-Security-Policy "sandbox allow-downloads; default-src 'none'; style-src 'unsafe-inline'; img-src 'self' data:; media-src 'self'"
        LogFormat "%a %m %U %>s %B" harbor
        CustomLog /dev/stderr harbor env=!readiness
        ServerLimit 1
        ThreadLimit 32
        StartServers 1
        ThreadsPerChild 32
        MinSpareThreads 1
        MaxSpareThreads 32
        MaxRequestWorkers 32
        KeepAlive On
        KeepAliveTimeout 3
        LimitRequestBody 0
        DavLockDB "runtime/locks"
        DirectoryIndex disabled
        TypesConfig /etc/apache2/mime.types
        DocumentRoot \(docRoot)
        <Directory "/">
          Options Indexes
          AllowOverride None
          AllowOverrideList None
          AcceptPathInfo Off
          IndexOptions FancyIndexing HTMLTable FoldersFirst NameWidth=* SuppressIcon Charset=UTF-8
          IndexIgnore .DAV .davfs.tmp* .ht* .harbordav
          Dav On
        """
        // The lock database and all Apache runtime files resolve under ServerRoot.
        if let credentials {
            config += "\n  AuthName HarborDAV\n  AuthType " + (share.digestAuth ? "Digest" : "Basic")
            config += "\n  AuthUserFile " + (try quoted(credentials.path)) + "\n  Require valid-user"
        } else { config += "\n  Require all granted" }
        if share.readOnly { config += "\n  AllowMethods GET HEAD OPTIONS PROPFIND" }
        config += "\n</Directory>\n"
        if let identity {
            config += """
            SSLEngine on
            SSLProtocol all -SSLv3 -TLSv1 -TLSv1.1
            SSLCertificateFile \(try quoted(identity.certificate.path))
            SSLCertificateKeyFile \(try quoted(identity.privateKey.path))

            """
        }
        // Set the directory's canvas before first paint, including when JavaScript is disabled.
        let canvas = "#1c2837"
        var head = "<meta name='color-scheme' content='dark'><meta name='theme-color' content='\(canvas)'>" +
                   "<style>:root{color-scheme:dark;--canvas:\(canvas);--ink:#edf4f9;background-color:var(--canvas);color:var(--ink)}</style>" +
                   "<link rel='icon' type='image/x-icon' href='\(Self.markPath).ico?v=2'>" +
                   "<link rel='apple-touch-icon' sizes='180x180' href='\(Self.markPath).png?v=2'>"
        let script = state.appendingPathComponent("web/index.js")
        if FileManager.default.fileExists(atPath: script.path) {
            let encoded = try Data(contentsOf: script).base64EncodedString()
            // No private state path is ever exposed via an HTTP alias.
            head += "<script nonce='\(token)' src='data:application/javascript;base64,\(encoded)'></script>"
            config += "Header always set Content-Security-Policy \"default-src 'none'; connect-src 'self'; img-src 'self' data:; style-src 'unsafe-inline'; script-src 'nonce-\(token)'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'\" \"expr=-d %{REQUEST_FILENAME}\"\n"
        }
        config += "IndexHeadInsert \(try quoted(head))\n"
        var mountNames = Set<String>()
        var roots = ["/"]
        var folders = [root]
        var links: [String] = []
        for mount in share.mounts {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_. "))
            let name = mount.name
            guard !name.isEmpty, !name.hasPrefix("."), name.utf8.count <= 255,
                  name == name.trimmingCharacters(in: .whitespaces),
                  name.unicodeScalars.allSatisfy(allowed.contains),
                  mountNames.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted else {
                throw DAVError("附加目录名称重复或含有无效字符：\(name)")
            }
            let directory = try shareDirectory(mount.folder, privateDirectory: state, allowOffline: true)
            let existing = root.appendingPathComponent(name)
            var fileInfo = stat()
            if lstat(existing.path, &fileInfo) == 0 {
                guard try physicalURL(existing.path).path == directory.path else {
                    throw DAVError("主文件夹中已有同名条目：\(name)")
                }
            } else if errno != ENOENT { throw DAVError("无法检查目录入口：\(name)") }
            let parts = directory.pathComponents.map { $0.lowercased() }
            let rootParts = root.pathComponents.map { $0.lowercased() }
            let overlapsMount = folders.dropFirst().contains { folder in
                let other = folder.pathComponents.map { $0.lowercased() }
                return parts.starts(with: other) || other.starts(with: parts)
            }
            guard !rootParts.starts(with: parts), !overlapsMount else {
                throw DAVError("附加目录与其他共享目录重叠：\(name)")
            }
            if parts.starts(with: rootParts) {
                let relative = directory.pathComponents.dropFirst(rootParts.count).joined(separator: "/")
                roots.append("/" + NSRegularExpression.escapedPattern(for: relative) + "/?")
            }
            folders.append(directory)
            // Mount names have already been restricted to letters, digits, spaces,
            // underscores, dashes, and periods. Encode each URL as a single segment.
            let urlName = name.utf8.map { b -> String in
                switch b {
                case 65...90, 97...122, 48...57, 45, 46, 95: return String(UnicodeScalar(b))
                default: return String(format: "%%%02X", b)
                }
            }.joined()
            links.append("<li><a href='/\(urlName)/'>\(name)</a></li>")
            config += "Alias \(try quoted("/" + name)) \(try quoted(directory.path))\n"
            roots.append("/" + NSRegularExpression.escapedPattern(for: name) + "/?")
        }
        // Keep the selected folder and each separately mounted folder in place.
        let rootPattern = "(?i)^(?:" + roots.joined(separator: "|") + ")$"
        let rootMethods = share.readOnly ? "GET HEAD OPTIONS PROPFIND" : "GET HEAD OPTIONS PROPFIND PROPPATCH LOCK UNLOCK"
        config += "<LocationMatch \(try quoted(rootPattern))>\n  AllowMethods \(rootMethods)\n</LocationMatch>\n"
        if !links.isEmpty {
            let nav = "<nav id='hd-mounts' aria-label='附加目录'><h2>附加目录</h2><ul>" + links.joined() + "</ul></nav>"
            // Scope the HTML filter to the generated index at the root. PROPFIND
            // still gets the normal XML response from mod_dav.
            let hidden = try share.mounts.map { try quoted($0.name) }.joined(separator: " ")
            config += """
            <LocationMatch "^/$">
              IndexIgnore \(hidden)
              AddOutputFilterByType SUBSTITUTE text/html
              Substitute "s|</h1>|</h1>\(nav)|n"
              SubstituteMaxLineLength 8m
            </LocationMatch>

            """
        }
        config += """
        <LocationMatch "(?i)(?:^|/)(?:\\.DAV|\\.davfs\\.tmp[^/]*|\\.harbordav|\\.ht[^/]*)(?:/|$)">
          Require all denied
        </LocationMatch>

        """
        // Resolve the traditional URL before authorization so anonymous bookmark
        // readers can discover the icon. Files, directories (even aliases), links
        // and all DAV methods retain their normal sharing semantics.
        if useDefaultIcon {
            config += """
            RewriteEngine On
            RewriteCond %{REQUEST_METHOD} ^(GET|HEAD)$
            RewriteCond "%{DOCUMENT_ROOT}/favicon.ico" !-f
            RewriteCond "%{DOCUMENT_ROOT}/favicon.ico" !-d
            RewriteCond "%{DOCUMENT_ROOT}/favicon.ico" !-l
            RewriteRule "^/favicon\\.ico$" "\(Self.markPath).ico" [PT,L]

            """
        }
        // All other reserved paths still match the deny rule above.
        let resourceRoot = try physicalURL(resources.path)
        var icons: [URL] = []
        for (ext, mime) in [("ico", "image/x-icon"), ("png", "image/png")] {
            let file = resourceRoot.appendingPathComponent("harbor-mark." + ext)
            var entry = stat()
            guard lstat(file.path, &entry) == 0, (entry.st_mode & S_IFMT) == S_IFREG else {
                throw DAVError("找不到站点图标，请确认应用资源完整。")
            }
            let route = Self.markPath + "." + ext
            let match = "^" + NSRegularExpression.escapedPattern(for: route) + "$"
            config += "Alias \(try quoted(route)) \(try quoted(file.path))\n"
            config += "<LocationMatch \(try quoted(match))>\n"
            if share.authentication { config += "  AuthType None\n" }
            config += """
              Require all granted
              AllowMethods GET HEAD
              ForceType \(mime)
              Header set Cache-Control "public, no-cache"
            </LocationMatch>

            """
            icons.append(file)
        }
        let profile = try fileSandbox(state, credentials: credentials, identity: identity,
                                      folders: folders, readOnly: share.readOnly, helper: helper, icons: icons)
        return (config, profile)
    }
    private func fileSandbox(_ state: URL, credentials: URL?, identity: TLSIdentity?,
                             folders: [URL], readOnly: Bool, helper: URL, icons: [URL]) throws -> String {
        let statePath = try physicalURL(state.path)
        let runtime = try quoted(statePath.appendingPathComponent("runtime").path)
        let config = try quoted(statePath.appendingPathComponent("httpd.conf").path)
        let executable = try quoted(physicalURL(helper.path).path)
        // Kernel path checks apply to recursive operations as well as the final
        // target of a symbolic link. Runtime files are kept apart from secrets.
        var profile = """
        (version 1)
        (allow default)
        (deny file-read-data)
        (deny file-write*)
        (allow file-read-data
          (literal "/") (subpath "/System/Library") (subpath "/System/Volumes/Preboot") (subpath "/usr/lib") (subpath "/usr/libexec/apache2")
          (literal \(executable)) (subpath "/usr/share") (subpath "/dev")
          (subpath "/private/etc/ssl") (literal "/private/etc/apache2/mime.types")
          (literal "/private/etc/localtime") (subpath "/private/var/db/timezone")
          (literal \(config)))
        (allow file-read-data file-write* (subpath \(runtime)))
        (allow file-write* (literal "/dev/stderr") (literal "/dev/fd/2")
          (literal "/dev/null") (literal "/dev/tty"))

        """
        for file in [credentials, identity?.certificate, identity?.privateKey].compactMap({ $0 }) + icons {
            profile += "(allow file-read-data (literal \(try quoted(physicalURL(file.path).path))))\n"
        }
        for folder in folders {
            let path = try quoted(folder.path)
            profile += "(allow file-read-data (subpath \(path)))\n"
            if !readOnly {
                profile += "(allow file-write* (subpath \(path)))\n"
            }
        }
        if !readOnly {
            for folder in folders {
                profile += "(deny file-write-create file-write-unlink (literal \(try quoted(folder.path))))\n"
            }
        }
        for icon in icons {
            profile += "(deny file-write* (literal \(try quoted(icon.path))))\n"
        }
        if Bundle.main.bundleURL.pathExtension == "app" {
            let app = try quoted(physicalURL(Bundle.main.bundleURL.path).path)
            profile += "(deny file-write* (subpath \(app)))\n"
        }
        return profile
    }
}
