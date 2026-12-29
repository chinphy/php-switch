import Foundation

struct LocalError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Module: Identifiable {
    let name: String
    let version: String?
    var file: URL? = nil
    var edit: IniEdit? = nil
    var locked: String? = nil
    var builtIn = false
    var loaded: Bool { version != nil }
    var id: String { name.lowercased() }
    var display: String {
        switch id {
        case "swoole": return "Swoole"
        case "swow": return "Swow"
        case "redis": return "Redis"
        case "xdebug": return "Xdebug"
        case "apcu": return "APCu"
        case "mongodb": return "MongoDB"
        case "imagick": return "Imagick"
        case "openssl": return "OpenSSL"
        case "curl": return "cURL"
        default: return name
        }
    }
}

struct Runtime: Identifiable {
    let version: String
    let php: URL
    let ini: URL?
    let directory: URL
    let config: ExtensionConfig
    var modules: [String: Module]
    var id: String { version }
    var enabled: Int { modules.values.filter(\.loaded).count }
    var command: String {
        let prefix = LocalPHP.pathPrefix(for: php).replacingOccurrences(of: "'", with: "'\\''")
        return "export PATH='\(prefix)':\"$PATH\""
    }
    var swoole: String { modules["swoole"]?.version ?? "未启用" }
    var orderedModules: [Module] {
        let priority = ["swoole", "redis", "swow", "xdebug", "apcu", "zend opcache", "intl", "openssl", "curl", "mbstring", "pdo"]
        return modules.values.sorted { left, right in
            if (left.edit != nil) != (right.edit != nil) { return left.edit != nil }
            let a = priority.firstIndex(of: left.id) ?? priority.count
            let b = priority.firstIndex(of: right.id) ?? priority.count
            return a == b ? left.id < right.id : a < b
        }
    }
}

struct Inventory {
    var versions: [Runtime] = []
    var selected: String? // Saved default. Browsing lives in Model.
    var warnings: [String] = []
    var incomplete = false

    func version(_ id: String?) -> Runtime? {
        versions.first { $0.id == id }
    }
}

struct LocalPHP {
    let home: URL
    private let roots: [URL]
    private static let systemRoots = ["/opt/homebrew/opt", "/usr/local/opt", "/Applications/MAMP/bin/php"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, roots: [URL] = systemRoots) {
        self.home = home
        self.roots = roots
    }

    private var defaultFile: URL { home.appendingPathComponent(".php-switch/default") }
    var defaultVersion: String? {
        guard let info = try? FileManager.default.attributesOfItem(atPath: defaultFile.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let size = info[.size] as? NSNumber, size.intValue <= 256,
              let text = try? String(contentsOf: defaultFile, encoding: .utf8) else { return nil }
        let version = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }

    private static func validVersion(_ version: String) -> Bool {
        version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+[a-zA-Z0-9.\-]*\z"#, options: .regularExpression) != nil
    }

    /// Keep the stable opt path, but inspect a keg only once even when old
    /// Homebrew aliases for other branches point to the very same binary.
    private func candidates(preferring version: String? = nil) throws -> [URL] {
        let fm = FileManager.default
        var binaries = [URL]()
        var seen = Set<String>()
        for root in roots {
            let entries: [URL]
            do {
                entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            } catch CocoaError.fileReadNoSuchFile { continue }
            catch { throw LocalError("无法读取 PHP 安装目录 \(root.path)。" + error.localizedDescription) }
            let installs = entries.filter { $0.lastPathComponent.hasPrefix("php") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            var preferred: [URL] = []
            var remaining: [URL] = []
            for install in installs {
                let binary = install.appendingPathComponent("bin/php")
                let resolved = binary.resolvingSymlinksInPath()
                guard fm.isExecutableFile(atPath: binary.path),
                      (try? resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let prefix = resolved.deletingLastPathComponent().deletingLastPathComponent()
                let rack = prefix.deletingLastPathComponent()
                let canonical = root.appendingPathComponent(rack.lastPathComponent + "/bin/php")
                let inCellar = rack.deletingLastPathComponent().lastPathComponent == "Cellar"
                let hasCanonicalPath = inCellar && rack.lastPathComponent.hasPrefix("php") &&
                    canonical.resolvingSymlinksInPath().path == resolved.path
                let url = hasCanonicalPath ? canonical : binary
                guard !url.path.contains(":"), url.path.rangeOfCharacter(from: .controlCharacters) == nil,
                      seen.insert(resolved.path).inserted else { continue }
                // Keg and MAMP folder names are only hints. Preserve root precedence,
                // then verify PHP_VERSION even when the folder appears to match.
                let release = prefix.lastPathComponent.split(separator: "_").first.map(String.init)
                if let version, (inCellar && release == version) || install.lastPathComponent == "php" + version {
                    preferred.append(url)
                } else {
                    remaining.append(url)
                }
            }
            binaries += preferred + remaining
        }
        return binaries
    }

    func execute(_ executable: String, _ args: [String], environment: [String: String] = [:],
                 diagnostics: Bool = false, timeoutInterval: TimeInterval = 15) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = home.path
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = env.merging(environment) { _, new in new }
        process.currentDirectoryURL = home
        let output = Pipe()
        process.standardOutput = output
        if diagnostics { process.standardError = output }
        else { process.standardError = FileHandle.nullDevice }
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutInterval, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        finished.wait()
        let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw LocalError(result.isEmpty ? "无法执行 " + executable + "，退出码 \(process.terminationStatus)。" : String(result.prefix(300)))
        }
        return result
    }

    /// A bounded queue keeps full refreshes responsive on machines with many
    /// installations. Each job owns its result. Read it only after the queue drains.
    private final class VersionProbe: Operation, @unchecked Sendable {
        let binary: URL
        let backend: LocalPHP
        private(set) var result: Result<Runtime, Error>?

        init(_ binary: URL, backend: LocalPHP) {
            self.binary = binary
            self.backend = backend
        }

        override func main() {
            result = Result { try backend.inspect(binary) }
        }
    }

    func scan(allowEmpty: Bool = false) throws -> Inventory {
        var inventory = Inventory(selected: defaultVersion)
        let jobs = try candidates().map { VersionProbe($0, backend: self) }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.addOperations(jobs, waitUntilFinished: true)
        // Resolve equal versions in root order regardless of probe completion order.
        var seen = Set<String>()
        for job in jobs {
            do {
                guard let item = try job.result?.get(), Self.validVersion(item.version) else {
                    throw LocalError("无法识别 PHP 版本号。")
                }
                if seen.insert(item.version).inserted { inventory.versions.append(item) }
            } catch {
                inventory.incomplete = true
                inventory.warnings.append("\(job.binary.path) 检测失败，\(error.localizedDescription)")
            }
        }
        guard !inventory.versions.isEmpty || (allowEmpty && jobs.isEmpty) else {
            throw LocalError(inventory.warnings.first ?? "没有检测到可用的 PHP。请检查 Homebrew 或 MAMP 安装。")
        }
        inventory.versions.sort { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        let detected = inventory.versions
        for index in detected.indices {
            for (id, module) in detected[index].modules {
                guard let edit = module.edit else { continue }
                let shared = detected.indices.contains { $0 != index && detected[$0].config.includes(edit.file) }
                if shared || inventory.incomplete {
                    inventory.versions[index].modules[id]?.edit = nil
                    inventory.versions[index].modules[id]?.locked = shared ? "多个 PHP 版本共用这份配置" : "部分 PHP 版本检测失败，无法确认配置独立"
                }
            }
        }
        if let selected = inventory.selected, !inventory.versions.contains(where: { $0.id == selected }) {
            inventory.warnings.append("原默认版本 \(selected) 不可用，请重新选择。")
        }
        return inventory
    }

    private struct Report: Decodable {
        let php: String
        let ini: String
        let directory: String
        let scanned: String
        let scanPath: String
        let modules: [String: String]
    }

    private func inspect(_ url: URL) throws -> Runtime {
        let code = #"""
        $modules = [];
        foreach (get_loaded_extensions() as $name) {
            $modules[$name] = phpversion($name) ?: '版本未知';
        }
        $scan = getenv('PHP_INI_SCAN_DIR');
        echo json_encode([
            'php' => PHP_VERSION,
            'ini' => php_ini_loaded_file() ?: '',
            'directory' => ini_get('extension_dir'),
            'scanned' => php_ini_scanned_files() ?: '',
            'scanPath' => $scan === false ? PHP_CONFIG_FILE_SCAN_DIR : $scan,
            'modules' => $modules,
        ], defined('JSON_INVALID_UTF8_SUBSTITUTE') ? JSON_INVALID_UTF8_SUBSTITUTE : 0);
        """#
        let data = try execute(url.path, ["-d", "display_errors=stderr", "-r", code])
        let report = try JSONDecoder().decode(Report.self, from: Data(data.utf8))
        let core = try execute(url.path, ["-n", "-r", #"echo implode("\n", get_loaded_extensions());"#])
        let builtins = Set(core.lowercased().split(separator: "\n").map(String.init))
        let dir = URL(fileURLWithPath: report.directory, isDirectory: true, relativeTo: home).standardizedFileURL
        let scanned = report.scanned.components(separatedBy: ",\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.map { URL(fileURLWithPath: $0) }
        let folders = report.scanPath.split(separator: ":").filter { $0.first == "/" }
            .map { URL(fileURLWithPath: String($0), isDirectory: true) }
        let ini = report.ini.isEmpty ? nil : URL(fileURLWithPath: report.ini)
        let config = ExtensionConfig(main: ini, scanned: scanned, directories: folders)
        var modules: [String: Module] = [:]
        for (name, number) in report.modules {
            modules[name.lowercased()] = Module(name: name, version: number)
        }
        config.populate(&modules, directory: dir, builtins: builtins)
        return Runtime(version: report.php, php: url, ini: ini, directory: dir, config: config, modules: modules)
    }

    /// Do not load extensions or user configuration when resolving a terminal default.
    func binary(for version: String) throws -> URL {
        guard Self.validVersion(version) else { throw LocalError("PHP 版本号无效。") }
        for binary in try candidates(preferring: version) {
            if (try? execute(binary.path, ["-n", "-r", "echo PHP_VERSION;"], timeoutInterval: 2)) == version {
                return binary
            }
        }
        throw LocalError("未找到 PHP \(version)，请刷新版本列表。")
    }

    static func pathPrefix(for php: URL) -> String {
        let bin = php.deletingLastPathComponent()
        let sbin = bin.deletingLastPathComponent().appendingPathComponent("sbin")
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: sbin.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return bin.path + ":" + sbin.path
        }
        return bin.path
    }

    func changeDefault(_ version: String?) throws {
        let fm = FileManager.default
        if let version { _ = try binary(for: version) }
        if let info = try? fm.attributesOfItem(atPath: defaultFile.path),
           info[.type] as? FileAttributeType != .typeRegular {
            throw LocalError("~/.php-switch/default 不是普通文件，已保留原内容。")
        }
        if let version {
            try fm.createDirectory(at: defaultFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            try Data((version + "\n").utf8).write(to: defaultFile, options: .atomic)
        } else if unlink(defaultFile.path) != 0 && errno != ENOENT {
            throw LocalError("无法清除默认版本，请检查 ~/.php-switch/default 的权限。")
        }
        guard defaultVersion == version else { throw LocalError("默认版本写入失败，请检查 ~/.php-switch/default 的权限。") }
    }

    func info(_ item: Runtime, module: Module) throws -> String {
        guard module.loaded else { throw LocalError("此扩展未加载。") }
        return try execute(item.php.path, ["-d", "display_errors=stderr", "--ri", module.name])
    }
}
