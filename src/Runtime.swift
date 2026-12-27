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
    var command: String { "php-switch " + version }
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
    var selected: String? // Saved php-switch default. Browsing lives in Model.
    var warnings: [String] = []
    var incomplete = false

    func version(_ id: String?) -> Runtime? {
        versions.first { $0.id == id }
    }
}

struct LocalPHP {
    let home: URL
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }
    var script: URL { home.appendingPathComponent(".php-switch/php-switch.sh") }
    var defaultVersion: String? {
        let file = home.appendingPathComponent(".php-switch/default")
        return (try? String(contentsOf: file, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Use the same zsh functions as the user's terminal. No shell interpolation of paths or versions.
    private func shell(_ command: String, _ args: [String] = []) throws -> String {
        guard FileManager.default.isReadableFile(atPath: script.path) else {
            throw LocalError("找不到 ~/.php-switch/php-switch.sh，请确认脚本位置。")
        }
        let source = "source \"$HOME/.php-switch/php-switch.sh\" || exit 1\n"
        return try execute("/bin/zsh", ["-f", "-c", source + command, "php-switch"] + args)
    }

    func execute(_ executable: String, _ args: [String], environment: [String: String] = [:],
                 diagnostics: Bool = false) throws -> String {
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
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw LocalError(result.isEmpty ? "无法执行 " + executable + "，请在终端检查 php-switch。" : String(result.prefix(300)))
        }
        return result
    }

    /// A bounded queue keeps full refreshes responsive on machines with many
    /// installations. Each job owns its result. Read it only after the queue drains.
    private final class VersionProbe: Operation, @unchecked Sendable {
        let version: String
        let binary: URL
        let backend: LocalPHP
        private(set) var result: Result<Runtime, Error>?

        init(_ version: String, directory: String, backend: LocalPHP) {
            self.version = version
            self.binary = URL(fileURLWithPath: directory).appendingPathComponent("php")
            self.backend = backend
        }

        override func main() {
            result = Result { try backend.inspect(binary) }
        }
    }

    func scan(allowEmpty: Bool = false) throws -> Inventory {
        // Sourcing the script already ran its discovery function, even without a saved default.
        let list = try shell(#"""
        for version in ${(Onk)_PHP_SWITCH_SEEN}; do
          printf '%s\t%s\n' "$version" "${_PHP_SWITCH_SEEN[$version]}"
        done
        """#)
        var inventory = Inventory(selected: defaultVersion)
        let jobs: [VersionProbe] = list.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 1)
            guard fields.count == 2, fields[1].first == "/" else { return nil }
            return VersionProbe(String(fields[0]), directory: String(fields[1]), backend: self)
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.addOperations(jobs, waitUntilFinished: true)
        // Preserve php-switch ordering, regardless of which PHP answered first.
        for job in jobs {
            do {
                guard let item = try job.result?.get(), item.version == job.version else {
                    throw LocalError("PHP 版本已变化，请刷新。")
                }
                inventory.versions.append(item)
            } catch {
                inventory.incomplete = true
                inventory.warnings.append("PHP \(job.version) 检测失败，\(error.localizedDescription)")
            }
        }
        guard !inventory.versions.isEmpty || (allowEmpty && jobs.isEmpty) else {
            throw LocalError(inventory.warnings.first ?? "没有检测到可用的 PHP。请在终端运行 php-switch 检查安装。")
        }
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

    func changeDefault(_ version: String?) throws {
        if let version, version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+[a-zA-Z0-9.\-]*$"#, options: .regularExpression) == nil {
            throw LocalError("PHP 版本号无效。")
        }
        _ = try shell(#"php-switch "$1""#, [version ?? "reset"])
        guard defaultVersion == version else { throw LocalError("默认版本写入失败，请检查 ~/.php-switch/default 的权限。") }
    }

    func info(_ item: Runtime, module: Module) throws -> String {
        guard module.loaded else { throw LocalError("此扩展未加载。") }
        return try execute(item.php.path, ["-d", "display_errors=stderr", "--ri", module.name])
    }
}
