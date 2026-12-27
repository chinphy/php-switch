import Foundation
import Darwin

/// Validate before touching a running master. A failed preflight must leave
/// the old process serving its requests, even when the edited config is invalid.
struct FPMCheck {
    let addresses: [String]
    let pidFile: String?
    let poolListeners: [String: String]

    init(target: FPMTarget, preview: (pool: String, address: String)? = nil) throws {
        let args = try target.launchArguments()
        let binary = target.executable.path
        guard FileManager.default.isReadableFile(atPath: target.config.path) else {
            throw LocalError("未找到可读取的配置文件 \(target.config.path)。")
        }
        let version = try FPMCommand.run(binary, ["-n", "-v"])
        guard version.status == 0, version.text.hasPrefix("PHP " + target.version + " (fpm-fcgi)") else {
            throw LocalError("PHP-FPM 与选择的 PHP \(target.version) 版本不一致。请刷新版本列表。")
        }
        var flags = args
        if !flags.contains("-O") && !flags.contains("--force-stderr") { flags.append("-O") }
        if !flags.contains("-y") && !flags.contains("--fpm-config") { flags += ["-y", target.config.path] }
        // Override a single pool in an isolated wrapper for port preflight.
        // The same wrapper lets us inspect quiet configs with log_level=error.
        func testFile(_ override: String) throws -> FPMCommand.Output {
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent("php-switch-check-" + UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: folder) }
            let link = folder.appendingPathComponent("original.conf")
            let test = folder.appendingPathComponent("check.conf")
            try fm.createSymbolicLink(at: link, withDestinationURL: target.config)
            let config = "[global]\ninclude = \"\(link.path)\"\n" + override + "[global]\nlog_level = notice\n"
            try config.write(to: test, atomically: true, encoding: .utf8)
            let verbose = flags.map { $0 == target.config.path ? test.path : $0 }
            return try FPMCommand.run(binary, verbose + ["-tt"])
        }
        let response: FPMCommand.Output
        if let preview {
            guard preview.pool.range(of: #"\A[A-Za-z0-9_@.+-]+\z"#, options: .regularExpression) != nil,
                  FPMEndpoint(preview.address) != nil else {
                throw LocalError("进程池名称或监听地址无法安全预检。")
            }
            response = try testFile("[\(preview.pool)]\nlisten = \(preview.address)\n")
        } else {
            let result = try FPMCommand.run(binary, flags + ["-tt"])
            response = result.status == 0 && !result.text.contains("NOTICE:") ? try testFile("") : result
        }
        // A full FPM dump may include environment variables or credentials.
        // Retain only listen addresses, the PID file, and concise error lines.
        let lines = response.text.split(whereSeparator: \.isNewline)
        guard response.status == 0 else {
            let errors = lines.filter { $0.contains("ERROR:") || $0.contains("failed to open") }
                .prefix(3).map { String($0.prefix(250)) }.joined(separator: "\n")
            throw LocalError("PHP-FPM 配置检查失败。请检查 \(target.config.path)。\n" + errors)
        }
        var listeners = [String](), pid: String?, pool = "", pools = [String: String]()
        for line in lines {
            guard let start = line.range(of: "NOTICE:")?.upperBound else { continue }
            let body = line[start...].trimmingCharacters(in: .whitespaces)
            if body.hasPrefix("["), body.hasSuffix("]") {
                pool = String(body.dropFirst().dropLast())
                continue
            }
            let parts = body.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, !parts[1].isEmpty, parts[1] != "undefined" else { continue }
            switch parts[0] {
            case "listen":
                listeners.append(parts[1])
                pools[pool] = parts[1]
            case "pm.status_listen": listeners.append(parts[1])
            case "pid": pid = parts[1]
            default: break
            }
        }
        guard !listeners.isEmpty else { throw LocalError("无法从 PHP-FPM 配置中确认监听地址。") }
        addresses = listeners
        pidFile = pid
        poolListeners = pools
    }

    func validate(previous: FPMStatus, all: [String: FPMStatus]) throws {
        if let pidFile, pidFile.hasPrefix("/") {
            let url = URL(fileURLWithPath: pidFile)
            guard FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path) else {
                throw LocalError("无法写入 PID 文件目录，请检查 \(pidFile)。")
            }
            if FileManager.default.fileExists(atPath: pidFile) {
                let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, (info.fileSize ?? 0) < 4096 else {
                    throw LocalError("PID 文件格式异常，请检查 \(pidFile)。")
                }
                let value = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
                if let pid = Int32(value), pid != previous.pid, pid > 1, FPMProcess(pid) != nil {
                    throw LocalError("PID 文件 \(pidFile) 已由进程 \(pid) 使用，请为此版本设置独立路径。")
                }
            }
        }
        var seen = Set<String>()
        for address in addresses {
            guard seen.insert(address).inserted else {
                throw LocalError("多个进程池使用相同的监听地址 \(address)，请检查 PHP-FPM 配置。")
            }
            if previous.state == .running && previous.listeners.contains(address) { continue }
            if let other = all.first(where: { $0.value.running && $0.value.listeners.contains(address) }) {
                throw LocalError("\(address) 正由 PHP \(other.key) 的 FPM 使用。请先停止该服务，或为当前版本配置其他监听地址。")
            }
            if address.hasPrefix("/") {
                let fm = FileManager.default
                guard address.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
                    throw LocalError("Socket 路径过长，请缩短路径。\n" + address)
                }
                if fm.fileExists(atPath: address) || (try? fm.destinationOfSymbolicLink(atPath: address)) != nil {
                    throw LocalError("Socket 路径已存在，请确认是否被占用。\n" + address)
                }
                guard fm.isWritableFile(atPath: URL(fileURLWithPath: address).deletingLastPathComponent().path) else {
                    throw LocalError("无法写入 Socket 所在目录。\n" + address)
                }
            } else {
                try Self.checkTCP(address, owned: previous.state == .running ? previous.listeners : [])
            }
        }
    }

    // Probe by binding locally, never by sending a request to the service.
    static func checkTCP(_ address: String, owned: [String] = []) throws {
        let split = address.lastIndex(of: ":")
        let port = split.map { String(address[address.index(after: $0)...]) } ?? address
        let raw = split.map { String(address[..<$0]).trimmingCharacters(in: CharacterSet(charactersIn: "[]")) } ?? ""
        let host = raw.isEmpty || raw == "*" ? "0.0.0.0" : raw
        guard let number = UInt16(port), number > 0 else { throw LocalError("无法识别监听地址 " + address) }
        if (raw.isEmpty || raw == "*") && owned.contains("[::]:\(number)") { return }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_NUMERICSERV
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(number), &hints, &results) == 0, let first = results else {
            throw LocalError("无法解析监听地址 " + address)
        }
        defer { freeaddrinfo(first) }
        var item: UnsafeMutablePointer<addrinfo>? = first
        while let current = item {
            let info = current.pointee
            item = info.ai_next
            var numeric = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(info.ai_addr, info.ai_addrlen, &numeric, socklen_t(numeric.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: numeric)
                let endpoint = (info.ai_family == AF_INET6 ? "[\(ip)]" : ip) + ":\(number)"
                if owned.contains(endpoint) { return }
            }
            let fd = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var reuse: Int32 = 1
            _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse)))
            if bind(fd, info.ai_addr, info.ai_addrlen) == 0 { return }
            if errno == EADDRINUSE { throw LocalError("监听地址 \(address) 已被占用。请检查其他服务或调整进程池的 listen 配置。") }
        }
        throw LocalError("当前用户无法监听 \(address)，请检查地址和端口。")
    }
}
