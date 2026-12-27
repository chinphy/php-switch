import Foundation
import Darwin

/// Keep the original host verbatim, including IPv6 brackets. A port-only
/// directive stays port-only. Never reinterpret a Unix socket as a TCP host.
struct FPMEndpoint: Equatable {
    let prefix: String
    let digits: String
    let port: Int

    init?(_ address: String) {
        guard address.range(of: #"\A(?:(?:\[[a-fA-F0-9:.%_-]+\]|[A-Za-z0-9_.-]+|\*):)?[0-9]{1,5}\z"#,
                            options: .regularExpression) != nil else { return nil }
        let tail = address.lastIndex(of: ":").map { address.index(after: $0) } ?? address.startIndex
        let digits = String(address[tail...])
        guard let number = Self.number(digits) else { return nil }
        self.prefix = String(address[..<tail])
        self.digits = digits
        self.port = number
    }

    static func number(_ value: String) -> Int? {
        guard (1...5).contains(value.utf8.count), value.utf8.allSatisfy({ (48...57).contains($0) }),
              let result = Int(value), (1...65535).contains(result) else { return nil }
        return result
    }

    var address: String { prefix + digits }
    func address(_ port: Int) -> String { prefix + String(port) }

    func overlaps(_ other: FPMEndpoint) -> Bool {
        guard port == other.port else { return false }
        let a = prefix.lowercased(), b = other.prefix.lowercased()
        let any = ["", "*:", "0.0.0.0:", "[::]:"]
        let local = ["localhost:", "127.0.0.1:", "[::1]:"]
        return a == b || any.contains(a) || any.contains(b) ||
            (local.contains(a) && local.contains(b) && (a == "localhost:" || b == "localhost:"))
    }
}

/// Only the decimal literal of a single, active listen directive is editable.
/// Original bytes and the file identity are checked again at commit time.
struct FPMPortEntry: Equatable, Identifiable {
    let pool: String
    let file: URL
    let endpoint: FPMEndpoint
    let source: String
    let range: NSRange
    let inode: UInt64
    let device: Int32
    var id: String { pool }

    static func read(_ target: FPMTarget) throws -> [Self] {
        let config = target.configuration()
        let pattern = try NSRegularExpression(pattern: #"(?i)^[ \t]*listen[ \t]*=[ \t]*(["']?)([^ \t"'#;]+)\1[ \t]*(?:[;#].*)?$"#)
        var entries = [Self](), counts = [String: Int]()
        for file in config.pools {
            var info = stat()
            guard lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size < 1_048_576 else {
                throw LocalError("进程池配置不是可独立修改的普通文件。请检查 \(file.path)。")
            }
            let text = try String(contentsOf: file, encoding: .utf8)
            var pool = ""
            for line in text.split(whereSeparator: \.isNewline) {
                let body = line.trimmingCharacters(in: .whitespaces)
                if body.hasPrefix("["), let end = body.firstIndex(of: "]") {
                    pool = body[body.index(after: body.startIndex)..<end].trimmingCharacters(in: .whitespaces)
                    continue
                }
                guard !pool.isEmpty, pool.lowercased() != "global", body.lowercased().hasPrefix("listen"),
                      let match = pattern.firstMatch(in: text, range: NSRange(line.startIndex..<line.endIndex, in: text)),
                      let value = Range(match.range(at: 2), in: text) else { continue }
                counts[pool, default: 0] += 1
                guard let endpoint = FPMEndpoint(String(text[value])) else { continue }
                let size = endpoint.digits.utf8.count
                let range = NSRange(location: NSMaxRange(match.range(at: 2)) - size, length: size)
                entries.append(Self(pool: pool, file: file, endpoint: endpoint, source: text, range: range,
                                    inode: info.st_ino, device: info.st_dev))
            }
        }
        let unique = entries.filter { counts[$0.pool] == 1 }
        guard !unique.isEmpty else {
            if !entries.isEmpty { throw LocalError("同一个进程池有多条 listen 配置，无法确定需要修改的行。") }
            if !config.addresses.isEmpty && config.addresses.allSatisfy({ $0.hasPrefix("/") }) {
                throw LocalError("此版本使用 Unix Socket，没有可修改的 TCP 端口。")
            }
            throw LocalError("找不到可直接修改的 TCP 监听端口。请检查进程池中的 listen 配置。")
        }
        return unique.sorted { $0.pool != $1.pool && ($0.pool == "www" || ($1.pool != "www" && $0.pool < $1.pool)) }
    }

    func changed(to port: Int) throws -> Data {
        guard (1...65535).contains(port), port != endpoint.port, let position = Range(range, in: source),
              source[position] == endpoint.digits else { throw LocalError("请输入与当前端口不同的有效端口号。") }
        return Data(source.replacingCharacters(in: position, with: String(port)).utf8)
    }

    func verifyIndependent(_ target: FPMTarget, among targets: [FPMTarget]) throws {
        let fm = FileManager.default
        let root = target.config.deletingLastPathComponent().resolvingSymlinksInPath().path
        var info = stat()
        guard file.resolvingSymlinksInPath().path.hasPrefix(root + "/"),
              lstat(file.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_dev == device, info.st_ino == inode, info.st_nlink == 1 else {
            throw LocalError("配置文件已变化、位于版本目录外或由多个路径共享，未修改。")
        }
        for other in targets where other.version != target.version {
            for url in other.configuration().pools {
                var otherInfo = stat()
                if stat(url.path, &otherInfo) == 0 && otherInfo.st_dev == device && otherInfo.st_ino == inode {
                    throw LocalError("PHP \(other.version) 也使用这份配置，请先为两个版本设置独立的进程池文件。")
                }
            }
        }
        guard info.st_uid == getuid(), fm.isWritableFile(atPath: file.path),
              fm.isWritableFile(atPath: file.deletingLastPathComponent().path) else {
            throw LocalError("当前用户无法安全写入 \(file.path)。请检查配置目录和文件权限。")
        }
    }
}

struct FPMPortPlan {
    let expected: FPMStatus
    let target: FPMTarget
    let entries: [FPMPortEntry]
    let used: [String: [String]]

    init(_ status: FPMStatus, manager: FPMManager) throws {
        guard let target = status.target, manager.targets.contains(target), status.canEditPort else {
            throw LocalError("无法核对当前版本的 PHP-FPM 服务，请刷新后重试。")
        }
        _ = try target.launchArguments()
        let entries = try FPMPortEntry.read(target)
        var used = [String: [String]]()
        for other in manager.targets {
            used[other.version] = other.configuration().addresses
        }
        self.expected = status
        self.target = target
        self.entries = entries
        self.used = used
    }

    func otherVersion(using endpoint: FPMEndpoint) -> String? {
        used.keys.sorted().first { id in
            id != target.version && (used[id] ?? []).compactMap(FPMEndpoint.init).contains(where: endpoint.overlaps)
        }
    }

    func suggestion(for entry: FPMPortEntry) -> Int? {
        let reserved = Set(used.values.flatMap { $0 }.compactMap { FPMEndpoint($0)?.port })
        let first = max(1023, entry.endpoint.port)
        for offset in 1...64 {
            let port = first + offset > 65535 ? 9000 + first + offset - 65536 : first + offset
            guard !reserved.contains(port) else { continue }
            if (try? FPMCheck.checkTCP(entry.endpoint.address(port))) != nil { return port }
        }
        return nil
    }
}
