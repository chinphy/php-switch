import Foundation
import Darwin

enum FPMAction: String, CaseIterable, Identifiable {
    case start = "启动", restart = "重启", stop = "停止"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .start: return "play.fill"
        case .stop: return "stop.fill"
        case .restart: return "arrow.clockwise"
        }
    }
}

struct FPMStatus: Equatable {
    enum State: String {
        case checking = "检测中", stopped = "已停止", running = "运行中", waiting = "启动中"
        case external = "外部运行", failed = "异常", unavailable = "不可用", unknown = "状态未知"
    }
    var state: State
    var target: FPMTarget?
    var pid: Int32?
    var listeners = [String]()
    var detail = ""
    var running: Bool { state == .running || state == .external }
    var addresses: String { listeners.joined(separator: "、") }
    var canEditPort: Bool { target != nil && (state == .stopped || state == .running) }

    func allows(_ action: FPMAction) -> Bool {
        guard target != nil else { return false }
        switch action {
        case .start: return state == .stopped
        case .restart: return state == .running || state == .failed
        case .stop: return state == .running || state == .waiting || state == .failed
        }
    }
}

struct FPMTarget: Equatable {
    let version: String
    let executable: URL
    let config: URL
    let label: String
    let serviceFile: URL?
    var domain: String { "gui/" + String(getuid()) }
    var service: String { domain + "/" + label }

    static func discover(_ runtime: Runtime, brew: Homebrew, home: URL) -> FPMTarget? {
        let fm = FileManager.default
        let root = runtime.php.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
        guard let binary = ["sbin/php-fpm", "bin/php-fpm"].map({ root.appendingPathComponent($0) })
            .first(where: { fm.isExecutableFile(atPath: $0.path) }) else { return nil }
        if let record = BrewInstallation(runtime, in: brew) {
            let key = "homebrew.mxcl." + record.formula.name
            let user = home.appendingPathComponent("Library/LaunchAgents/" + key + ".plist")
            let bundled = root.appendingPathComponent(key + ".plist")
            let file = [user, bundled].first { fm.fileExists(atPath: $0.path) }
            let branch = BrewFormula.branch(of: runtime.version)
            return FPMTarget(version: runtime.id, executable: binary.resolvingSymlinksInPath(),
                             config: brew.prefix.appendingPathComponent("etc/php/\(branch)/php-fpm.conf"),
                             label: key, serviceFile: file)
        }

        // A non-Homebrew distribution can still include its own FPM daemon.
        guard runtime.id.range(of: #"\A[0-9]+(\.[0-9]+){2}[A-Za-z0-9.-]*\z"#, options: .regularExpression) != nil,
              !root.path.contains("/Cellar/") else { return nil }
        let paths = [root.appendingPathComponent("etc/php-fpm.conf"), root.appendingPathComponent("conf/php-fpm.conf"),
                     runtime.ini?.deletingLastPathComponent().appendingPathComponent("php-fpm.conf")].compactMap { $0 }
        let config = paths.first { fm.isReadableFile(atPath: $0.path) } ?? paths[0]
        return FPMTarget(version: runtime.id, executable: binary.resolvingSymlinksInPath(), config: config,
                         label: "local.chinphy.PHPSwitch.fpm." + runtime.id, serviceFile: nil)
    }

    func owns(_ path: String) -> Bool {
        path.hasPrefix("/") && URL(fileURLWithPath: path).resolvingSymlinksInPath().path == executable.path
    }

    /// Match the service to the PHP installed in this exact keg. Never bootstrap
    /// a different program, a shell wrapper, or an alternative pool configuration.
    func launchArguments() throws -> [String] {
        guard let serviceFile else { return ["-F", "-O", "-y", config.path] }
        let data = try Data(contentsOf: serviceFile)
        guard let props = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              props["Label"] as? String == label, let args = props["ProgramArguments"] as? [String],
              let program = args.first, owns(program), (props["Program"] as? String).map(owns) ?? true,
              props["UserName"] == nil else {
            throw LocalError("服务文件与 PHP \(version) 的可执行文件不匹配，请检查 \(serviceFile.path)。")
        }
        let flags = Array(args.dropFirst())
        guard flags.contains("-F") || flags.contains("--nodaemonize") else {
            throw LocalError("此服务没有在前台运行 PHP-FPM，无法由 launchd 安全管理。")
        }
        var it = flags.makeIterator()
        while let arg = it.next() {
            switch arg {
            case "-F", "--nodaemonize", "-O", "--force-stderr", "-n", "--no-php-ini": continue
            case "-y", "--fpm-config":
                if it.next() == config.path { continue }
                fallthrough
            default: throw LocalError("服务使用了自定义参数，请检查 \(serviceFile.path)。")
            }
        }
        return flags
    }

    /// Also cover distributions that ship FPM without a launchd property list.
    /// A temporary plist never registers a login item. launchd keeps the job in
    /// the current user's domain after the application exits.
    func bootstrap() throws {
        let flags = try launchArguments()
        if let serviceFile {
            try FPMCommand.launch(["bootstrap", domain, serviceFile.path])
        } else {
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent("php-switch-fpm-" + UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: folder) }
            let plist = folder.appendingPathComponent(label + ".plist")
            let job: [String: Any] = ["Label": label, "ProgramArguments": [executable.path] + flags,
                                      "RunAtLoad": true, "KeepAlive": false]
            try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: plist)
            try FPMCommand.launch(["bootstrap", domain, plist.path])
        }
    }

    // Display an estimate without executing FPM or touching logs on each poll.
    // The authoritative configuration for an action comes from php-fpm -tt.
    func configuration() -> (addresses: [String], pools: [URL]) {
        var seen = Set<String>(), pools = [URL](), addresses = [String]()
        func read(_ file: URL, depth: Int) {
            guard depth < 8, seen.count < 100, seen.insert(file.standardizedFileURL.path).inserted,
                  let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) < 1_048_576,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return }
            for line in text.split(whereSeparator: \.isNewline) {
                let body = line.trimmingCharacters(in: .whitespaces)
                guard !body.hasPrefix(";"), !body.hasPrefix("#"), let index = body.firstIndex(of: "=") else { continue }
                let name = body[..<index].trimmingCharacters(in: .whitespaces).lowercased()
                guard name == "listen" || name == "pm.status_listen" || name == "include" else { continue }
                let raw = body[body.index(after: index)...].prefix { $0 != ";" }
                let value = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'"))
                if value.isEmpty { continue }
                if name != "include" {
                    if !addresses.contains(value) { addresses.append(value) }
                    if !pools.contains(file) { pools.append(file) }
                } else {
                    let path = URL(fileURLWithPath: value, relativeTo: file.deletingLastPathComponent()).standardizedFileURL
                    let dir = path.deletingLastPathComponent()
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
                    for next in names.sorted() where fnmatch(path.lastPathComponent, next, FNM_PERIOD) == 0 {
                        read(dir.appendingPathComponent(next), depth: depth + 1)
                    }
                }
            }
        }
        read(config, depth: 0)
        return (addresses, pools)
    }
}
