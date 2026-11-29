import CryptoKit
import Darwin
import Foundation

struct NetworkInterface: Hashable {
    let name: String
    let address: String
}

struct TLSIdentity {
    let certificate: URL
    let privateKey: URL
}

private struct IdentityError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Identity {
    private static let openssl = "/usr/bin/openssl"

    static func interfaces() -> [NetworkInterface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var result = Set<NetworkInterface>()
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let item = entry.pointee
            guard let address = item.ifa_addr,
                  address.pointee.sa_family == AF_INET,
                  item.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host,
                              socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            result.insert(NetworkInterface(name: String(cString: item.ifa_name), address: ip))
        }
        return result.sorted {
            if $0.address.hasPrefix("127.") != $1.address.hasPrefix("127.") {
                return $1.address.hasPrefix("127.")
            }
            return ($0.name, $0.address) < ($1.name, $1.address)
        }
    }

    private static func validate(username: String, password: String) throws {
        guard !username.isEmpty, !username.hasPrefix("-"), !username.hasPrefix("#"),
              username == username.trimmingCharacters(in: .whitespacesAndNewlines),
              !username.contains(":"), username.rangeOfCharacter(from: .controlCharacters) == nil,
              username.utf8.count <= 255 else {
            throw IdentityError("请使用有效的用户名。用户名不能以 - 或 # 开头，也不能包含冒号或控制字符。")
        }
        guard !password.isEmpty, password.utf8.count <= 72 else {
            throw IdentityError("登录密码须为 1 至 72 个 UTF-8 字节。")
        }
        guard !password.contains("\n"), !password.contains("\r"), !password.utf8.contains(0) else {
            throw IdentityError("密码不能包含换行或空字符。")
        }
    }

    static func digestHash(username: String, password: String) throws -> String {
        try validate(username: username, password: password)
        let prefix = username + ":HarborDAV:"
        let hash = Insecure.MD5.hash(data: Data((prefix + password).utf8))
        return prefix + hash.map { String(format: "%02x", $0) }.joined()
    }

    static func passwordHash(username: String, password: String) throws -> String {
        try validate(username: username, password: password)
        let output = try run("/usr/sbin/htpasswd", ["-niB", "-C", "10", username], secret: password,
                             failure: "系统未能生成登录凭据。")
        let line = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .newlines)
        guard line.hasPrefix(username + ":$2"), !line.contains("\n") else {
            throw IdentityError("系统未能生成 bcrypt 登录凭据。")
        }
        return line
    }

    static func generate(in directory: URL, hosts: [String]) throws -> TLSIdentity {
        var names = Set(["DNS:localhost", "IP:127.0.0.1"])
        for host in hosts where host != "0.0.0.0" && host != "::" {
            var ipv4 = in_addr()
            var ipv6 = in6_addr()
            if inet_pton(AF_INET, host, &ipv4) == 1 || inet_pton(AF_INET6, host, &ipv6) == 1 {
                names.insert("IP:" + host)
            } else {
                let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
                let labels = host.split(separator: ".", omittingEmptySubsequences: false)
                guard !host.isEmpty, host.utf8.count <= 253,
                      labels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 && $0.first != "-" && $0.last != "-" &&
                          $0.unicodeScalars.allSatisfy(allowed.contains) }) else {
                    throw IdentityError("无法为该主机名签发证书。")
                }
                names.insert("DNS:" + host.lowercased())
            }
        }
        return try createIdentity(in: directory) { identity in
            _ = try run(openssl, ["req", "-new", "-x509", "-newkey", "rsa:3072", "-nodes", "-sha256",
                                  "-days", "365", "-batch", "-subj", "/CN=HarborDAV",
                                  "-addext", "subjectAltName=" + names.sorted().joined(separator: ","),
                                  "-addext", "basicConstraints=critical,CA:FALSE",
                                  "-addext", "keyUsage=critical,digitalSignature,keyEncipherment",
                                  "-addext", "extendedKeyUsage=serverAuth",
                                  "-keyout", identity.privateKey.path, "-out", identity.certificate.path],
                        failure: "系统未能生成自签名证书。")
        }
    }

    static func importPKCS12(_ file: URL, password: String, in directory: URL) throws -> TLSIdentity {
        let arguments = ["pkcs12", "-in", file.path, "-passin", "stdin"]
        let failure = "无法读取 PKCS#12 文件，请检查证书文件和导入口令。"
        return try createIdentity(in: directory) { identity in
            let leaf = try run(openssl, arguments + ["-clcerts", "-nokeys"], secret: password, failure: failure)
            let chain = try run(openssl, arguments + ["-cacerts", "-nokeys"], secret: password, failure: failure)
            let certificates = blocks(in: leaf, label: "CERTIFICATE")
            guard certificates.count == 1 else {
                throw IdentityError("请选择包含一个服务器证书及对应私钥的 PKCS#12 文件。")
            }
            let allCertificates = certificates + blocks(in: chain, label: "CERTIFICATE")
            try Data(allCertificates.joined().utf8).write(to: identity.certificate)
            let keys = try run(openssl, arguments + ["-nocerts", "-nodes"], secret: password, failure: failure)
            let keyBlocks = ["PRIVATE KEY", "RSA PRIVATE KEY", "EC PRIVATE KEY"].flatMap { blocks(in: keys, label: $0) }
            guard keyBlocks.count == 1 else { throw IdentityError("PKCS#12 文件需要包含一个可用的私钥。") }
            try Data(keyBlocks[0].utf8).write(to: identity.privateKey)
            let mismatch = "导入的证书与私钥不匹配。"
            let fromCertificate = try run(openssl, ["x509", "-in", identity.certificate.path, "-noout", "-pubkey"], failure: mismatch)
            let fromKey = try run(openssl, ["pkey", "-in", identity.privateKey.path, "-pubout"], failure: mismatch)
            guard fromCertificate == fromKey else { throw IdentityError(mismatch) }
        }
    }

    private static func blocks(in data: Data, label: String) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        var remainder = text[...]
        var result: [String] = []
        while let begin = remainder.range(of: "-----BEGIN " + label + "-----"),
              let end = remainder[begin.upperBound...].range(of: "-----END " + label + "-----") {
            result.append(String(remainder[begin.lowerBound..<end.upperBound]) + "\n")
            remainder = remainder[end.upperBound...]
        }
        return result
    }

    // The caller owns this empty staging directory and publishes it only after success.
    private static func createIdentity(in directory: URL, write: (TLSIdentity) throws -> Void) throws -> TLSIdentity {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let type = try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType
        guard type == .typeDirectory, try fm.contentsOfDirectory(atPath: directory.path).isEmpty else {
            throw IdentityError("证书暂存目录必须为空。")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let identity = TLSIdentity(certificate: directory.appendingPathComponent("cert.pem"),
                                   privateKey: directory.appendingPathComponent("key.pem"))
        let files = [identity.certificate, identity.privateKey]
        do {
            for file in files {
                guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    throw IdentityError("无法创建证书文件。")
                }
            }
            try write(identity)
            for file in files { try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
            return identity
        } catch {
            for file in files { try? fm.removeItem(at: file) }
            throw error
        }
    }

    private static func run(_ executable: String, _ arguments: [String], secret: String? = nil, failure: String) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        if let secret {
            guard !secret.contains("\n"), !secret.contains("\r"), !secret.utf8.contains(0), secret.utf8.count <= 1023 else {
                throw IdentityError("口令不能包含换行、空字符或超过 1023 个 UTF-8 字节。")
            }
            let input = Pipe()
            try input.fileHandleForWriting.write(contentsOf: Data((secret + "\n").utf8))
            try input.fileHandleForWriting.close()
            process.standardInput = input
        } else {
            process.standardInput = FileHandle.nullDevice
        }
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw IdentityError(failure) }
        return data
    }
}
