import Foundation

enum BrewSource: String, CaseIterable {
    case core = "homebrew/core"
    case extra = "shivammathur/php"
    var title: String { self == .core ? "Homebrew 官方" : rawValue }
}

/// Construct names from brew's catalog or the name of a real Cellar rack.
/// Never pass a search field, opt alias or arbitrary tap to a modifying command.
struct BrewFormula: Hashable, Identifiable {
    let source: BrewSource
    let name: String
    var id: String { source.rawValue + "/" + name }
    var branch: String? { name == "php" ? nil : String(name.dropFirst(4)) }

    init?(_ text: String) {
        let parts = text.components(separatedBy: "/")
        guard parts.count == 1 || parts.count == 3, let token = parts.last,
              token.range(of: #"\Aphp(?:@[0-9]+\.[0-9]+)?\z"#, options: .regularExpression) != nil,
              let tap = BrewSource(rawValue: parts.count == 1 ? "homebrew/core" : parts.prefix(2).joined(separator: "/"))
        else { return nil }
        source = tap
        name = token
    }

    static func branch(of version: String) -> String {
        version.split(separator: ".").prefix(2).joined(separator: ".")
    }
}

struct BrewRelease: Equatable {
    let version: String
    let revision: Int
    let disabled: Bool
    let deprecated: Bool
    let development: Bool
    let pinned: Bool
    var keg: String { revision > 0 ? "\(version)_\(revision)" : version }
    var branch: String { BrewFormula.branch(of: version) }
}

struct BrewEntry: Identifiable, Equatable {
    let formula: BrewFormula
    let release: BrewRelease?
    var id: String { formula.id }
    var requiresTrust: Bool { release == nil && formula.source == .extra }
    var branch: String? { release?.branch ?? formula.branch }
    var title: String { "PHP " + (release?.version ?? branch ?? "当前版") }
}

struct BrewCatalog {
    var entries = [BrewEntry]()
    var warning = ""
}

typealias BrewProgress = @Sendable (String) -> Void

struct Homebrew: Equatable {
    let prefix: URL
    var executable: URL { prefix.appendingPathComponent("bin/brew") }
    var cellar: URL { prefix.appendingPathComponent("Cellar") }

    static let roots = ["/opt/homebrew", "/usr/local"].map { Homebrew(prefix: URL(fileURLWithPath: $0)) }
    static var system: Homebrew {
        roots.first { FileManager.default.isExecutableFile(atPath: $0.executable.path) } ?? roots[0]
    }

    func verify() throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw LocalError("未找到 Homebrew。请先安装 Homebrew，再重新检测。")
        }
        guard try run(["--prefix"]) == prefix.path else {
            throw LocalError("Homebrew 的安装目录已经变化，请刷新后再试。")
        }
    }

    // Ask only about the two supported PHP sources. Search includes the local PHP
    // tap if present, without adding a tap, executing a recipe, or granting trust.
    func catalog() throws -> BrewCatalog {
        try verify()
        let output = try run(["search", "--formula", #"/^(shivammathur\/php\/)?php(@[0-9]+\.[0-9]+)?$/"#])
        let keys = Set(output.split(whereSeparator: \.isWhitespace).compactMap { BrewFormula(String($0)) })
        guard !keys.isEmpty else { throw LocalError("Homebrew 没有返回可用的 PHP 配方，请检查配方索引。") }
        var result = BrewCatalog()
        var warnings = [String]()
        for source in BrewSource.allCases {
            var group = keys.filter { $0.source == source }.sorted { $0.id < $1.id }
            if source == .extra, !group.isEmpty, let trust = try trustedItems() {
                let unknown = group.filter { !trust.contains($0) }
                result.entries += unknown.map { BrewEntry(formula: $0, release: nil) }
                group.removeAll { !trust.contains($0) }
            }
            if group.isEmpty { continue }
            do {
                result.entries += try info(group)
            } catch {
                // One retired formula must not hide every remaining PHP release.
                for key in group {
                    if let item = try? info([key]).first { result.entries.append(item) }
                    else { warnings.append(key.name) }
                }
            }
        }
        guard !result.entries.isEmpty else { throw LocalError("无法读取 PHP 配方，请检查 Homebrew 和网络后重试。") }
        result.entries.sort {
            let left = $0.branch ?? "999.0", right = $1.branch ?? "999.0"
            if left != right { return left.compare(right, options: .numeric) == .orderedDescending }
            return $0.id < $1.id
        }
        if !warnings.isEmpty { result.warning = "暂时无法读取 " + warnings.joined(separator: "、") }
        return result
    }

    private struct Trust: Decodable {
        let taps: [String]
        let formulae: [String]
        func contains(_ key: BrewFormula) -> Bool {
            taps.contains(key.source.rawValue) || formulae.contains(key.id)
        }
    }

    private func trustedItems() throws -> Trust? {
        do {
            let json = try run(["trust", "--json=v1"])
            return try JSONDecoder().decode(Trust.self, from: Data(json.utf8))
        } catch {
            let text = error.localizedDescription.lowercased()
            if text.contains("unknown command") || text.contains("no such command") { return nil }
            throw error
        }
    }

    func entry(_ key: BrewFormula) throws -> BrewEntry {
        if key.source == .extra, let trust = try trustedItems(), !trust.contains(key) {
            return BrewEntry(formula: key, release: nil)
        }
        guard let item = try info([key]).first else { throw LocalError("找不到配方 " + key.id) }
        return item
    }

    /// Invoked only by the explicit, per-formula confirmation in the sheet.
    func trust(_ key: BrewFormula) throws {
        guard key.source == .extra else { throw LocalError("无需信任官方配方。") }
        try verify()
        let catalog = try run(["search", "--formula", #"/^(shivammathur\/php\/)php(@[0-9]+\.[0-9]+)?$/"#])
        guard catalog.split(whereSeparator: \.isWhitespace).contains(Substring(key.id)) else {
            throw LocalError("本机没有找到配方 \(key.id)，没有更改信任设置。")
        }
        _ = try run(["trust", "--formula", key.id])
    }

    private struct Index: Decodable {
        struct Record: Decodable {
            struct Versions: Decodable { let stable: String? }
            struct URLs: Decodable {
                struct Source: Decodable { let url: String? }
                let stable: Source?
            }
            let name: String
            let tap: String
            let versions: Versions
            let revision: Int
            let disabled: Bool
            let deprecated: Bool
            let pinned: Bool
            let urls: URLs?
        }
        let formulae: [Record]
    }

    func info(_ keys: [BrewFormula]) throws -> [BrewEntry] {
        guard !keys.isEmpty else { return [] }
        let json = try run(["info", "--json=v2", "--formula"] + keys.map(\.id))
        let records = try JSONDecoder().decode(Index.self, from: Data(json.utf8)).formulae
        let entries = try records.map { item -> BrewEntry in
            guard let key = BrewFormula(item.tap + "/" + item.name), keys.contains(key),
                  let version = item.versions.stable,
                  version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil,
                  key.branch == nil || key.branch == BrewFormula.branch(of: version), item.revision >= 0 else {
                throw LocalError("Homebrew 返回的配方名称、来源或版本与目标不匹配，请刷新后重试。")
            }
            let dev = item.urls?.stable?.url?.contains("github.com/php/php-src/archive/") == true
            return BrewEntry(formula: key, release: BrewRelease(version: version, revision: item.revision,
                disabled: item.disabled, deprecated: item.deprecated, development: dev, pinned: item.pinned))
        }
        guard Set(entries.map(\.formula)) == Set(keys), entries.count == keys.count else {
            throw LocalError("Homebrew 返回的 PHP 配方不完整，请重新检测。")
        }
        return entries
    }

    /// Queries keep JSON on stdout separate from brew's warnings. Long-running
    /// operations can stream status without blocking either pipe or the UI.
    @discardableResult
    func run(_ args: [String], writing: Bool = false, progress: BrewProgress? = nil) throws -> String {
        try Task.checkCancellation()
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("php-switch-brew-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        func log(_ name: String) throws -> FileHandle {
            let path = temp.appendingPathComponent(name)
            guard fm.createFile(atPath: path.path, contents: nil) else { throw LocalError("无法创建临时日志。") }
            return try FileHandle(forWritingTo: path)
        }
        let stdout = try log("out"), stderr = try log("err")
        defer { try? stdout.close(); try? stderr.close() }
        let task = Process()
        task.executableURL = executable
        task.arguments = args
        task.currentDirectoryURL = prefix
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = prefix.path + "/bin:" + prefix.path + "/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
        for name in ["NO_AUTO_UPDATE", "NO_ANALYTICS", "NO_AUTOREMOVE", "NO_INSTALL_CLEANUP",
                     "NO_INSTALLED_DEPENDENTS_CHECK", "NO_INSTALL_UPGRADE", "NO_ENV_HINTS", "NO_COLOR"] {
            env["HOMEBREW_" + name] = "1"
        }
        env["HOMEBREW_ASK"] = nil
        env["LC_ALL"] = "en_US.UTF-8"
        env["GIT_TERMINAL_PROMPT"] = "0"
        task.environment = env
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = stdout
        task.standardError = stderr
        let done = DispatchSemaphore(value: 0)
        task.terminationHandler = { _ in done.signal() }
        try task.run()
        let deadline = Date().addingTimeInterval(120)
        var last = ""
        func output(_ name: String, limit: Int = 2_000_000) -> String {
            guard let file = try? FileHandle(forReadingFrom: temp.appendingPathComponent(name)) else { return "" }
            defer { try? file.close() }
            let size = (try? file.seekToEnd()) ?? 0
            try? file.seek(toOffset: size > limit ? size - UInt64(limit) : 0)
            return String(decoding: (try? file.readToEnd()) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        while done.wait(timeout: .now() + .milliseconds(350)) == .timedOut {
            // Do not interrupt brew in the middle of a filesystem transaction.
            if !writing && (Date() >= deadline || Task.isCancelled) {
                if task.isRunning { task.terminate() }
                try Task.checkCancellation()
                throw LocalError("Homebrew 查询超时，请检查网络后重试。")
            }
            if let progress {
                let text = output("out", limit: 4800)
                if text != last, !text.isEmpty { progress(text); last = text }
            }
        }
        let result = output("out")
        guard task.terminationStatus == 0 else {
            let problems = output("err").components(separatedBy: "\n")
            let start = problems.firstIndex { $0.hasPrefix("Error:") } ?? max(problems.count - 8, 0)
            let message = problems.dropFirst(start).prefix(14).joined(separator: "\n")
            let detail = message.isEmpty ? String(result.suffix(1300)) : String(message.prefix(1600))
            throw LocalError(detail.isEmpty ? "Homebrew 命令未能完成，请检查安装状态。" : detail)
        }
        return result
    }
}
