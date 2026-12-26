import Darwin
import Foundation

private struct CheckFailure: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

private func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw CheckFailure(reason: message) }
}

private struct Reply {
    let status: Int
    let headers: String
    let data: Data
    var body: String { String(decoding: data, as: UTF8.self) }
}

private struct Client {
    let directory: URL
    let base: String
    var options: [String] = []

    @discardableResult
    func request(_ method: String, _ path: String, headers: [String] = [], data: String? = nil,
                 expecting codes: [Int]) throws -> Reply {
        let headerFile = directory.appendingPathComponent("headers")
        let bodyFile = directory.appendingPathComponent("body")
        let process = Process()
        let output = Pipe()
        process.standardOutput = output
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var arguments = ["-q", "--noproxy", "*", "--silent", "--show-error", "--max-time", "6",
                         "--request", method, "--dump-header", headerFile.path,
                         "--output", bodyFile.path, "--write-out", "%{http_code}"]
        if method == "HEAD" { arguments.append("--head") }
        for header in headers { arguments += ["--header", header] }
        if let data {
            let input = directory.appendingPathComponent("input")
            try Data(data.utf8).write(to: input)
            arguments += ["--data-binary", "@" + input.path]
        }
        process.arguments = arguments + options + [base + path]
        try process.run()
        let statusText = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try check(process.terminationStatus == 0, "\(method) /\(path): curl failed (\(process.terminationStatus)).")
        let reply = Reply(status: Int(statusText) ?? 0,
                          headers: try String(contentsOf: headerFile, encoding: .utf8),
                          data: try Data(contentsOf: bodyFile))
        try check(codes.contains(reply.status),
                  "\(method) /\(path): expected \(codes), received \(reply.status)\n\(reply.body.prefix(600))")
        return reply
    }
}

private final class Suite {
    let directory: URL
    let root: URL
    let extra: URL
    let state: URL
    let resources: URL
    let store: ShareStore
    let port: Int
    let primary: UUID
    let secondary: UUID
    private let fm = FileManager.default

    init(directory: URL, browser: URL) throws {
        self.directory = directory
        root = directory.appendingPathComponent("Primary")
        extra = directory.appendingPathComponent("附加文件夹")
        state = directory.appendingPathComponent("State")
        resources = directory.appendingPathComponent("Test Resources")
        let other = directory.appendingPathComponent("Secondary")
        for folder in [root, extra, other, resources] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("other folder".utf8).write(to: extra.appendingPathComponent("note.txt"))
        port = try availablePort()
        // Write-method checks only touch disposable copies of the build assets.
        for file in [browser.lastPathComponent, "harbor-mark.ico", "harbor-mark.png", "matte-grain.png"] {
            try fm.copyItem(at: browser.deletingLastPathComponent().appendingPathComponent(file),
                            to: resources.appendingPathComponent(file))
        }
        store = ShareStore(directory: state, script: resources.appendingPathComponent(browser.lastPathComponent))
        let ids = store.add([root, other])
        guard ids.count == 2 else { throw CheckFailure(reason: store.errorMessage ?? "Cannot create shares.") }
        primary = ids[0]
        secondary = ids[1]
        for var share in store.shares {
            share.host = "127.0.0.1"
            share.port = port
            share.readOnly = false
            if share.id == primary { share.mounts = [Mount(name: "extra", folder: extra.path)] }
            store.update(share)
        }
        try check(store.errorMessage == nil, store.errorMessage ?? "")
    }

    private func wait(for phase: SharePhase, id: UUID) throws {
        let until = ProcessInfo.processInfo.systemUptime + 12
        while store.phase(id) != phase && ProcessInfo.processInfo.systemUptime < until {
            if phase == .running && store.phase(id) == .stopped { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.025))
        }
        try check(store.phase(id) == phase,
                  "Expected \(phase), actual \(store.phase(id)).\n\(store.logs(id).joined(separator: "\n"))")
    }

    private func start() throws {
        store.toggle(primary)
        try wait(for: .running, id: primary)
    }

    private func stop() throws {
        store.toggle(primary)
        try wait(for: .stopped, id: primary)
    }

    private func edit(_ modify: (inout Share) -> Void) throws {
        guard var share = store.shares.first(where: { $0.id == primary }) else {
            throw CheckFailure(reason: "Missing primary share.")
        }
        modify(&share)
        store.update(share)
        try check(store.errorMessage == nil, store.errorMessage ?? "")
    }

    private func negotiates(_ version: String) throws -> Bool {
        let probe = Process()
        let input = Pipe()
        let output = Pipe()
        probe.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        probe.arguments = ["s_client", "-quiet", "-connect", "127.0.0.1:\(port)",
                           "-" + version, "-servername", "localhost"]
        probe.standardInput = input
        probe.standardOutput = output
        probe.standardError = output
        try probe.run()
        // A complete HTTP response proves the chosen protocol carried application data.
        // s_client can also print the requested protocol when negotiation fails.
        let request = "GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n"
        try input.fileHandleForWriting.write(contentsOf: Data(request.utf8))
        try input.fileHandleForWriting.close()
        let transcript = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        probe.waitUntilExit()
        return transcript.contains("HTTP/1.1 401")
    }

    private func brandIcons(_ client: Client) throws {
        let prefix = ".harbordav/brand-v1/mark"
        for directory in ["", "extra/"] {
            let html = try client.request("GET", directory, expecting: [200]).body
            let head = html.components(separatedBy: "</head>").first ?? ""
            for link in ["rel='icon'", "href='/\(prefix).ico?v=2'", "rel='apple-touch-icon'",
                         "sizes='180x180'", "href='/\(prefix).png?v=2'"] {
                try check(head.contains(link), "Missing original HTML icon link in /\(directory): \(link)")
            }
        }
        for (ext, mime) in [("ico", "image/x-icon"), ("png", "image/png")] {
            let route = prefix + "." + ext
            let input = resources.appendingPathComponent("harbor-mark." + ext)
            let expected = try Data(contentsOf: input)
            let reply = try client.request("GET", route, expecting: [200])
            try check(reply.data == expected && !expected.isEmpty, "Incorrect bytes at /" + route)
            let headers = try client.request("HEAD", route, expecting: [200]).headers.lowercased()
            try check(headers.contains("content-type: " + mime) &&
                      headers.contains("content-length: " + String(expected.count)), "Incorrect icon headers")
            try client.request("PROPFIND", route, headers: ["Depth: 0"], expecting: [403, 405])
            try client.request("PUT", route, data: "denied", expecting: [403, 405])
            try client.request("DELETE", route, expecting: [403, 405])
            try client.request("COPY", "extra/note.txt", headers: ["Destination: " + client.base + route],
                               expecting: [403, 405])
            try check(try Data(contentsOf: input) == expected, "A reserved image was modified")
        }
        for closed in [".harbordav/brand-v1/", ".harbordav/brand-v1/browser.js", ".harbordav/users"] {
            try client.request("GET", closed, expecting: [403])
        }
        let icon = try Data(contentsOf: resources.appendingPathComponent("harbor-mark.ico"))
        try check(try client.request("GET", "favicon.ico", expecting: [200]).data == icon,
                  "Traditional icon discovery failed")
        try client.request("PROPFIND", "favicon.ico", headers: ["Depth: 0"], expecting: [404])
        try check(!(try client.request("PROPFIND", "", headers: ["Depth: 1"], expecting: [207]).body.contains("favicon.ico")),
                  "A synthetic icon appeared in the WebDAV collection")
        // A file created after launch takes over the conventional browser URL.
        try client.request("PUT", "favicon.ico", data: "share icon", expecting: [201])
        try check(try client.request("GET", "favicon.ico", expecting: [200]).body == "share icon",
                  "A same-name shared file was shadowed")
        let favicon = root.appendingPathComponent("favicon.ico")
        let saved = directory.appendingPathComponent("saved-favicon")
        try fm.moveItem(at: favicon, to: saved)
        try fm.createDirectory(at: favicon, withIntermediateDirectories: false)
        try client.request("GET", "favicon.ico", expecting: [301])
        try fm.removeItem(at: favicon)
        try fm.createSymbolicLink(at: favicon, withDestinationURL: saved)
        try client.request("GET", "favicon.ico", expecting: [403, 404])
        try fm.removeItem(at: favicon)
        try fm.moveItem(at: saved, to: favicon)
        print("PASS  HTML icon links, exact asset routes, MIME types, read-only icons and user-owned favicon.ico")
    }

    private func fileOperations(_ client: Client) throws {
        let caps = try client.request("OPTIONS", "", expecting: [200])
        try check(caps.headers.lowercased().contains("dav:"), "OPTIONS omitted DAV capabilities.")
        let html = try client.request("GET", "", expecting: [200])
        try check(html.headers.lowercased().contains("text/html"), "Browser did not receive an HTML directory.")
        let item = "upload%20one.txt"
        try client.request("MKCOL", "items", expecting: [201])
        try client.request("PUT", "items/" + item, data: "abcdefghijk", expecting: [201])
        let listing = try client.request("PROPFIND", "items/", headers: ["Depth: 1"], expecting: [207])
        try check(listing.body.contains(item), "PROPFIND omitted the upload.")
        let bytes = try client.request("GET", "items/" + item, headers: ["Range: bytes=2-5"], expecting: [206])
        try check(bytes.body == "cdef", "Range returned incorrect bytes.")
        try client.request("COPY", "items/" + item, headers: ["Destination: " + client.base + "copy.txt"], expecting: [201])
        try client.request("MOVE", "copy.txt", headers: ["Destination: " + client.base + "moved.txt"], expecting: [201])
        let moved = try client.request("GET", "moved.txt", expecting: [200])
        try check(moved.body == "abcdefghijk", "Moved file contents changed.")
        try client.request("GET", "copy.txt", expecting: [404])

        let lockBody = """
        <d:lockinfo xmlns:d="DAV:"><d:lockscope><d:exclusive/></d:lockscope>
        <d:locktype><d:write/></d:locktype><d:owner>smoke</d:owner></d:lockinfo>
        """
        let lock = try client.request("LOCK", "moved.txt",
                                      headers: ["Depth: 0", "Timeout: Second-120", "Content-Type: application/xml"],
                                      data: lockBody, expecting: [200])
        let token = lock.headers.split(whereSeparator: \.isNewline)
            .first { $0.lowercased().hasPrefix("lock-token:") }?
            .dropFirst("Lock-Token:".count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let token, !token.isEmpty else { throw CheckFailure(reason: "LOCK omitted its token.") }
        try client.request("PUT", "moved.txt", data: "busy", expecting: [423])
        try client.request("UNLOCK", "moved.txt", headers: ["Lock-Token: " + token], expecting: [204])
        try client.request("DELETE", "moved.txt", expecting: [204])
        try client.request("GET", "moved.txt", expecting: [404])

        let extraFile = try client.request("GET", "extra/note.txt", expecting: [200])
        try check(extraFile.body == "other folder", "Attached directory served wrong file.")
        try client.request("PUT", "extra/new.txt", data: "written through alias", expecting: [201])
        let inExtra = try String(contentsOf: extra.appendingPathComponent("new.txt"), encoding: .utf8)
        try check(inExtra == "written through alias", "Attached directory upload did not reach disk.")
        print("PASS  File operations, HTML, PROPFIND, byte ranges, locking, and attached directory")
    }

    private func browserVisibility(_ client: Client) throws {
        let fixture = root.appendingPathComponent("listing")
        try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
        let names = [".DS_Store", ".中文文件", "finder-flag.txt", "finder-info.txt", "visible.txt", ".htprivate"]
        for name in names {
            try Data("fixture".utf8).write(to: fixture.appendingPathComponent(name))
        }
        for name in [".隐藏目录", ".harbordav", ".DAV"] {
            try fm.createDirectory(at: fixture.appendingPathComponent(name), withIntermediateDirectories: false)
        }
        try check(chflags(fixture.appendingPathComponent("finder-flag.txt").path, UInt32(UF_HIDDEN)) == 0,
                  "Cannot set the macOS hidden flag on the fixture.")
        var finderInfo = [UInt8](repeating: 0, count: 32)
        finderInfo[8] = 0x40
        let result = finderInfo.withUnsafeBytes { buffer in
            setxattr(fixture.appendingPathComponent("finder-info.txt").path, "com.apple.FinderInfo",
                     buffer.baseAddress, buffer.count, 0, XATTR_NOFOLLOW)
        }
        try check(result == 0, "Cannot set the Finder invisible flag on the fixture.")

        let hidden = [".DS_Store", ".中文文件", ".隐藏目录", "finder-flag.txt", "finder-info.txt"]
        func verifyHTML(_ path: String, show: Bool) throws -> String {
            let body = try client.request("GET", path, expecting: [200]).body
            let decoded = body.removingPercentEncoding ?? body
            for name in hidden {
                try check(decoded.contains(name) == show, "Incorrect browser visibility for \(name) on /\(path)")
            }
            for name in [".htprivate", ".harbordav", ".DAV"] {
                try check(!decoded.contains("href=\"" + name), "Private entry appeared in HTML: \(name)")
            }
            try check(decoded.contains("visible.txt"), "Ordinary file missing from HTML")
            return body
        }

        let defaultPage = try verifyHTML("listing/", show: false)
        try check(defaultPage.contains("<noscript>") && defaultPage.contains("showHidden=1"), "Missing script-free control")
        let shown = try verifyHTML("listing/?showHidden=1&C=N&O=D", show: true)
        try check(shown.contains("&amp;showHidden=1") && shown.contains("showHidden=0"),
                  "Sort links or the script-free control lost visibility state")
        _ = try verifyHTML("listing/?C=N;O=D;showHidden=1", show: true)
        _ = try verifyHTML("listing/?showHidden=0", show: false)
        _ = try verifyHTML("listing/?other=showHidden=1", show: false)
        _ = try verifyHTML("listing/", show: false)
        for location in ["listing/", "listing/?showHidden=0", "listing/?showHidden=1"] {
            let dav = try client.request("PROPFIND", location, headers: ["Depth: 1"], expecting: [207]).body
            let decoded = dav.removingPercentEncoding ?? dav
            try check(hidden.allSatisfy(decoded.contains), "Browser visibility changed WebDAV listing for /\(location)")
        }
        try client.request("GET", "listing/.DS_Store", expecting: [200])
        try client.request("GET", "listing/.htprivate", expecting: [403])
        try client.request("GET", "listing/.harbordav/", expecting: [403])
        try client.request("GET", "listing/.DAV/", expecting: [403])
        print("PASS  Browser visibility, dotfiles, Finder flags, no-script links, sorting and independent DAV listing")
    }

    private func portEditing() throws {
        guard let share = store.shares.first(where: { $0.id == primary }) else {
            throw CheckFailure(reason: "Missing share for port edit.")
        }
        let config = state.appendingPathComponent("shares.json")
        let before = try Data(contentsOf: config)
        store.setPortText("6553", for: share)
        store.setPortText("65536", for: share)
        store.finishPortEdit(for: primary)
        store.toggle(primary)
        try check(store.phase(primary) == .stopped && store.errorMessage != nil,
                  "Starting with an invalid draft must not use the previous port.")
        try check(try Data(contentsOf: config) == before && store.portText(for: share) == "65536",
                  "An intermediate port was saved or the invalid draft was lost.")
        store.errorMessage = nil

        let editedPort = port == 65535 ? 65534 : port + 1
        store.setPortText(String(editedPort), for: share)
        store.finishPortEdit(for: primary)
        let saved = try JSONDecoder().decode([Share].self, from: Data(contentsOf: config))
        guard let edited = saved.first(where: { $0.id == primary }), edited.port == editedPort else {
            throw CheckFailure(reason: "Finishing a valid edit did not persist the port.")
        }
        // The next start must commit this edit before creating the listener.
        store.setPortText(String(port), for: edited)
    }

    func run() throws {
        let interfaces = [NetworkInterface(name: "utun0", address: "203.0.113.7"),
                          NetworkInterface(name: "en1", address: "198.51.100.20"),
                          NetworkInterface(name: "en0", address: "192.0.2.10")]
        let suggested = ShareStore.preferredHost(interfaces, primary: "utun0", orderedLAN: ["en0", "en1"])
        try check(suggested == "192.0.2.10", "Shared URL must prefer the first LAN interface when the default route is a VPN.")
        print("PASS  LAN address selection on a Mac using a VPN")
        defer { store.shutdown() }
        let http = Client(directory: directory, base: "http://127.0.0.1:\(port)/")
        try portEditing()
        try start()
        try fileOperations(http)
        print("PASS  Invalid port edits stay unsaved; starting binds to the corrected port")
        try brandIcons(http)
        try browserVisibility(http)

        store.toggle(secondary)
        try wait(for: .stopped, id: secondary)
        try check(store.errorMessage != nil, "Port collision did not report a startup error.")
        store.errorMessage = nil
        try http.request("GET", "extra/new.txt", expecting: [200])
        try stop()
        print("PASS  Port conflict leaves the first share reachable")

        try edit { $0.readOnly = true }
        try start()
        try http.request("PROPFIND", "", headers: ["Depth: 0"], expecting: [207])
        try http.request("GET", "extra/new.txt", expecting: [200])
        try http.request("PUT", "extra/new.txt", data: "cannot write", expecting: [403, 405])
        try http.request("DELETE", "extra/new.txt", expecting: [403, 405])
        try http.request("MKCOL", "new-dir", expecting: [403, 405])
        let unchanged = try http.request("GET", "extra/new.txt", expecting: [200])
        try check(unchanged.body == "written through alias", "Read-only share modified a file.")
        try stop()
        print("PASS  Read-only access and reuse of a stopped port")

        try edit { $0.authentication = true; $0.username = "smoke" }
        let oldPassword = UUID().uuidString
        let newPassword = UUID().uuidString
        try store.setPassword(oldPassword, for: primary)
        guard let share = store.shares.first(where: { $0.id == primary }) else { throw CheckFailure(reason: "Missing primary share.") }
        store.setPasswordDraft(newPassword, for: share)
        try start()
        try http.request("GET", ".harbordav/brand-v1/mark.ico", expecting: [200])
        try http.request("HEAD", ".harbordav/brand-v1/mark.png", expecting: [200])
        try http.request("GET", "favicon.ico", expecting: [401])
        try fm.removeItem(at: root.appendingPathComponent("favicon.ico"))
        try http.request("HEAD", "favicon.ico", expecting: [200])
        try http.request("PROPFIND", "favicon.ico", headers: ["Depth: 0"], expecting: [401])
        let challenge = try http.request("GET", "extra/new.txt", expecting: [401])
        try check(challenge.headers.lowercased().contains("www-authenticate: basic"), "Missing Basic challenge.")
        var authenticated = http
        authenticated.options = ["--basic", "--user", "smoke:" + oldPassword]
        try authenticated.request("GET", "extra/new.txt", expecting: [401])
        authenticated.options = ["--basic", "--user", "smoke:" + newPassword]
        try authenticated.request("GET", "extra/new.txt", expecting: [200])
        try stop()
        print("PASS  Startup saves the password draft, accepts the new password and refuses the old one")

        try edit { $0.digestAuth = true; $0.tlsMode = .generated }
        try start()
        let https = Client(directory: directory, base: "https://127.0.0.1:\(port)/", options: ["--insecure"])
        try https.request("GET", ".harbordav/brand-v1/mark.png", expecting: [200])
        let digest = try https.request("GET", "", expecting: [401])
        try check(digest.headers.lowercased().contains("www-authenticate: digest"), "Missing Digest challenge.")
        var secure = https
        secure.options += ["--digest", "--user", "smoke:" + newPassword]
        let answer = try secure.request("GET", "extra/new.txt", expecting: [200])
        try check(answer.body == "written through alias", "Authenticated HTTPS read returned wrong contents.")
        try check(try negotiates("tls1_2"), "TLS 1.2 negotiation failed.")
        let tls13 = try negotiates("tls1_3")
        print("INFO  TLS 1.3 handshake: " + (tls13 ? "available" : "unavailable"))
        try stop()
        print("PASS  Digest authentication and HTTPS with generated identity")

        let iconMount = directory.appendingPathComponent("icon mount")
        try fm.createDirectory(at: iconMount, withIntermediateDirectories: true)
        try Data("mounted collection".utf8).write(to: iconMount.appendingPathComponent("note.txt"))
        try edit {
            $0.authentication = false
            $0.tlsMode = .off
            $0.mounts.append(Mount(name: "favicon.ico", folder: iconMount.path))
        }
        try start()
        try http.request("GET", "favicon.ico", expecting: [301])
        try check(try http.request("GET", "favicon.ico/note.txt", expecting: [200]).body == "mounted collection",
                  "The icon shadowed a user-defined mount")
        try http.request("GET", "extra/new.txt", expecting: [200])
        try stop()
        print("PASS  HTTPS port released for HTTP restart")
    }
}

@main
private enum SmokeTest {
    static func main() {
        do {
            guard CommandLine.arguments.count == 2 else {
                throw CheckFailure(reason: "Pass the path to Resources/browser.js.")
            }
            let temp = FileManager.default.temporaryDirectory
                .appendingPathComponent("harbordav-smoke-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }
            let suite = try Suite(directory: temp, browser: URL(fileURLWithPath: CommandLine.arguments[1]))
            try suite.run()
        } catch {
            FileHandle.standardError.write(Data(("FAIL  " + error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }
}
