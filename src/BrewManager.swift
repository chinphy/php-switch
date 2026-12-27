import Foundation

enum BrewAction: String {
    case install = "安装", upgrade = "升级", remove = "卸载"

    func arguments(for formula: BrewFormula) -> [String] {
        switch self {
        case .install: return ["install", "--formula", "--skip-link", formula.id]
        case .upgrade: return ["upgrade", "--formula", formula.id]
        case .remove: return ["uninstall", "--formula", formula.id]
        }
    }
}

/// Homebrew can retain opt/php@X.Y aliases pointing at a different PHP. The
/// actual keg and its receipt, never that alias, establish which formula owns it.
struct BrewInstallation: Equatable {
    let formula: BrewFormula
    let version: String
    let keg: String
    let binary: String
    let linked: Bool
    let pinned: Bool

    static func owner(of dir: URL) -> BrewFormula? {
        struct Receipt: Decodable {
            struct Source: Decodable { let tap: String }
            let source: Source
        }
        let version = dir.lastPathComponent
        let name = dir.deletingLastPathComponent().lastPathComponent
        guard dir.resolvingSymlinksInPath().path == dir.path,
              version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+(?:_[0-9]+)?\z"#, options: .regularExpression) != nil,
              let data = try? Data(contentsOf: dir.appendingPathComponent("INSTALL_RECEIPT.json")),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              let key = BrewFormula(receipt.source.tap + "/" + name),
              key.branch == nil || key.branch == BrewFormula.branch(of: version) else { return nil }
        return key
    }

    init?(_ runtime: Runtime, in brew: Homebrew) {
        let path = runtime.php.resolvingSymlinksInPath()
        let dir = path.deletingLastPathComponent().deletingLastPathComponent()
        let rack = dir.deletingLastPathComponent()
        let name = rack.lastPathComponent
        let version = dir.lastPathComponent
        let opt = brew.prefix.appendingPathComponent("opt/" + name)
        guard rack.deletingLastPathComponent().path == brew.cellar.resolvingSymlinksInPath().path,
              path.path == dir.appendingPathComponent("bin/php").path,
              opt.resolvingSymlinksInPath().path == dir.path,
              let base = version.split(separator: "_").first.map(String.init),
              runtime.version == base || runtime.version == base + "-dev",
              let key = Self.owner(of: dir) else { return nil }
        formula = key
        self.version = runtime.version
        keg = version
        binary = path.path
        linked = brew.prefix.appendingPathComponent("bin/php").resolvingSymlinksInPath().path == path.path
        pinned = FileManager.default.fileExists(atPath: brew.prefix.appendingPathComponent("var/homebrew/pinned/" + name).path)
    }
}

struct BrewRequest: Equatable {
    let action: BrewAction
    let item: BrewEntry
    let current: BrewInstallation?
    var formula: BrewFormula { item.formula }
    var version: String { item.release?.version ?? current?.version ?? "" }
    var command: String { (["brew"] + action.arguments(for: formula)).joined(separator: " ") }
    var changesBranch: Bool {
        guard action == .upgrade, let current else { return false }
        return BrewFormula.branch(of: current.version) != item.release?.branch
    }
}

struct BrewPlan {
    let request: BrewRequest
    let inventory: Inventory
    let summary: String
    let replacesAlias: String?
    var wasDefault: Bool { request.current != nil && request.current?.version == inventory.selected }
    var needsReplacement: Bool { request.action == .remove && wasDefault }
    var replacements: [String] { inventory.versions.map(\.id).filter { $0 != request.current?.version } }
}

enum BrewDefault: Hashable {
    case unchanged, reset, version(String)
    var target: String? {
        if case let .version(id) = self { return id }
        return nil
    }
}

struct BrewResult {
    let inventory: Inventory
    let focus: String?
    let note: String
}

struct BrewManager {
    let brew: Homebrew
    let local: LocalPHP

    // Homebrew may retain inactive kegs after an upgrade followed by uninstall.
    // Reuse that rack only when all remaining receipts belong to the same source.
    private func inactiveBuilds(_ item: BrewEntry) throws -> [String] {
        let fm = FileManager.default
        let rack = brew.cellar.appendingPathComponent(item.formula.name)
        guard fm.fileExists(atPath: rack.path) else { return [] }
        let names = try fm.contentsOfDirectory(atPath: rack.path)
        let linked = brew.prefix.appendingPathComponent("var/homebrew/linked/" + item.formula.name)
        let opt = brew.prefix.appendingPathComponent("opt/" + item.formula.name)
        guard !fm.fileExists(atPath: linked.path),
              !opt.resolvingSymlinksInPath().path.hasPrefix(rack.path + "/"),
              names.allSatisfy({ build in
                  let keg = rack.appendingPathComponent(build)
                  return BrewInstallation.owner(of: keg) == item.formula &&
                      (item.release.map { $0.keg.compare(build, options: .numeric) == .orderedDescending } ?? true)
              }) else { throw LocalError("Homebrew 已有同名安装记录，请检查 " + rack.path) }
        return names
    }

    /// Any package occupying this rack, or a PHP already using this branch's
    /// Homebrew configuration, prevents a second install from another source.
    func occupant(_ item: BrewEntry, inventory: Inventory) -> Runtime? {
        inventory.versions.first { runtime in
            if runtime.version == item.release?.version { return true }
            let binary = runtime.php.resolvingSymlinksInPath().path
            guard binary.hasPrefix(brew.cellar.path + "/") else { return false }
            return binary.hasPrefix(brew.cellar.path + "/" + item.formula.name + "/")
                || BrewFormula.branch(of: runtime.version) == item.branch
        }
    }

    func installBlock(_ item: BrewEntry, inventory: Inventory) -> String? {
        if let other = occupant(item, inventory: inventory) {
            if BrewFormula.branch(of: other.version) == item.branch {
                return "本机已安装 PHP \(other.version)，可在版本菜单中升级。"
            }
            return "配方 \(item.formula.name) 当前由 PHP \(other.version) 使用。请从该版本的菜单检查升级。"
        }
        do { _ = try inactiveBuilds(item) } catch { return error.localizedDescription }
        if item.release?.disabled == true { return "Homebrew 已停用此配方。" }
        return nil
    }

    /// Only accept an old opt alias if its owner has a separate canonical opt
    /// path. brew install --skip-link will replace the alias, not that keg.
    private func oldAlias(_ item: BrewEntry, inventory: Inventory) throws -> String? {
        let opt = brew.prefix.appendingPathComponent("opt/" + item.formula.name)
        let fm = FileManager.default
        guard fm.fileExists(atPath: opt.path) || (try? fm.destinationOfSymbolicLink(atPath: opt.path)) != nil
        else { return nil }
        let path = opt.appendingPathComponent("bin/php").resolvingSymlinksInPath().path
        guard (try? fm.destinationOfSymbolicLink(atPath: opt.path)) != nil,
              let owner = inventory.versions.first(where: { $0.php.resolvingSymlinksInPath().path == path }),
              let record = BrewInstallation(owner, in: brew), record.formula.name == "php",
              item.formula.branch != nil else {
            throw LocalError("目录 \(opt.path) 已被占用，无法确认要替换的链接。")
        }
        return owner.id
    }

    private func checkService(_ key: BrewFormula) throws {
        struct Service: Decodable { let name: String; let status: String }
        let name = "homebrew.mxcl.\(key.name).plist"
        let paths = [local.home.appendingPathComponent("Library/LaunchAgents/" + name).path,
                     "/Library/LaunchDaemons/" + name]
        let data = try brew.run(["services", "list", "--json"])
        let list = try JSONDecoder().decode([Service].self, from: Data(data.utf8))
        let active = list.contains {
            ($0.name == key.name || $0.name == key.id) && !["none", "stopped"].contains($0.status)
        }
        if active || paths.contains(where: { FileManager.default.fileExists(atPath: $0) }) {
            throw LocalError("PHP-FPM 服务仍在运行或设置为自动启动。请先停止 \(key.name) 服务并通过原工具取消自动启动，再卸载 PHP。")
        }
    }

    func plan(_ request: BrewRequest) throws -> BrewPlan {
        try brew.verify()
        let state = try local.scan(allowEmpty: true)
        guard !state.incomplete else { throw LocalError("部分 PHP 无法检测，请先检查本机 PHP 后重试。") }
        var alias: String?
        if request.action == .install {
            guard request.current == nil else { throw LocalError("安装目标不正确。") }
            if let reason = installBlock(request.item, inventory: state) { throw LocalError(reason) }
            alias = try oldAlias(request.item, inventory: state)
        } else {
            guard let original = request.current, original.formula == request.formula,
                  let runtime = state.version(original.version),
                  BrewInstallation(runtime, in: brew) == original else {
                throw LocalError("PHP 或安装来源已变化，请刷新版本后重试。")
            }
            guard !original.pinned else { throw LocalError("此 PHP 已被 Homebrew 固定，请先检查固定设置。") }
            if let target = FPMTarget.discover(runtime, brew: brew, home: local.home),
               let state = FPMManager(targets: [target]).snapshot()[runtime.id],
               state.state != .stopped && state.state != .unavailable {
                throw LocalError("PHP \(runtime.id) 的 FPM 状态为“\(state.state.rawValue)”。请先确认服务已停止，再升级或卸载。")
            }
        }
        if request.action == .remove {
            try checkService(request.formula)
        } else {
            guard let release = request.item.release, try brew.entry(request.formula) == request.item else {
                throw LocalError("配方版本或信任状态已变化，请重新检查。")
            }
            guard !release.disabled, !release.pinned else { throw LocalError("配方已停用或被固定。") }
            if let previous = request.current {
                guard release.keg.compare(previous.keg, options: .numeric) == .orderedDescending else {
                    throw LocalError("PHP \(previous.version) 已是当前配方的最新版本。")
                }
                if state.versions.contains(where: { $0.id != previous.version &&
                    ($0.id == release.version || ($0.php.path.hasPrefix(brew.prefix.path + "/opt/") &&
                     BrewFormula.branch(of: $0.version) == release.branch)) }) {
                    throw LocalError("目标 PHP 分支已有其他安装，升级可能覆盖现有配置。")
                }
            }
        }
        var arguments = request.action.arguments(for: request.formula)
        arguments.insert("--dry-run", at: 1)
        let preview = try brew.run(arguments)
        let inactive = request.action == .install ? try inactiveBuilds(request.item) : []
        try Self.verifyPreview(preview, request: request, alias: alias, inactive: inactive)
        let lines = preview.components(separatedBy: "\n").filter {
            !$0.hasPrefix("==> Downloading ") && !$0.hasPrefix("Already downloaded:")
        }
        return BrewPlan(request: request, inventory: state, summary: lines.prefix(60).joined(separator: "\n"),
                        replacesAlias: alias)
    }

    /// Reject a plan redirected to a different formula by an old Homebrew alias.
    static func verifyPreview(_ output: String, request: BrewRequest, alias: String?, inactive: [String] = []) throws {
        let lines = output.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace).map(String.init) }
        let names = [request.formula.name, request.formula.id]
        let mismatch = LocalError("Homebrew 预检与所选 PHP 不一致，已停止操作。\n" + String(output.prefix(550)))
        if request.action == .remove {
            let removals = lines.filter { $0.starts(with: ["Would", "uninstall"]) }
            guard removals.count == 1, let row = removals.first, row.count >= 4, names.contains(row[2]),
                  row[3] == request.current?.keg else { throw mismatch }
            return
        }
        // Source builds can also list an unversioned name alone under a
        // separate heading. Only the detailed row describes the version change.
        let phpRows = lines.filter { $0.count > 1 && BrewFormula($0[0]) != nil }
        guard phpRows.count == 1, let row = phpRows.first, names.contains(row[0]),
              let target = request.item.release?.keg else { throw mismatch }
        if let separator = row.firstIndex(of: "->") {
            guard separator == 2, row.count > 3, row[3] == target,
                  row[1] == request.current?.keg || inactive.contains(row[1]) ||
                    (alias != nil && row[1].split(separator: "_").first.map(String.init) == alias)
            else { throw mismatch }
        } else {
            guard request.action == .install, row.count > 1, row[1] == target else { throw mismatch }
        }
    }

    func apply(_ plan: BrewPlan, replacement: BrewDefault, progress: @escaping BrewProgress) throws -> BrewResult {
        let request = plan.request
        progress("正在复核 PHP 版本、配置和 Homebrew 预检结果…")
        let fresh = try self.plan(request)
        guard fresh.inventory.selected == plan.inventory.selected,
              fresh.replacesAlias == plan.replacesAlias, fresh.summary == plan.summary,
              fresh.inventory.versions.map(\.id) == plan.inventory.versions.map(\.id) else {
            throw LocalError("PHP 安装、默认设置或依赖计划已变化，请重新检查。")
        }
        if fresh.needsReplacement {
            guard replacement == .reset || fresh.replacements.contains(replacement.target ?? "") else {
                throw LocalError("请为新终端选择一个有效的默认版本，或取消默认设置。")
            }
        } else if replacement != .unchanged { throw LocalError("默认版本已变化，请重新检查。") }
        guard local.defaultVersion == fresh.inventory.selected else { throw LocalError("默认版本已变化，请重试。") }
        do {
            // The CLI requires at least one PHP to reset a default. Switch before
            // removing the last keg, and restore it if brew declines removal.
            if fresh.needsReplacement { try local.changeDefault(replacement.target) }
            progress("正在执行 " + request.command)
            try brew.run(request.action.arguments(for: request.formula), writing: true, progress: progress)
            progress("正在重新检测 PHP 和扩展…")
            return try verifyResult(fresh)
        } catch {
            if fresh.needsReplacement, let old = request.current, local.defaultVersion == replacement.target,
               FileManager.default.isExecutableFile(atPath: old.binary),
               let live = try? local.scan(allowEmpty: true), let original = live.version(old.version),
               BrewInstallation(original, in: brew) == old {
                do { try local.changeDefault(old.version) }
                catch let restore {
                    throw LocalError(error.localizedDescription + "\n默认版本未能还原。" + restore.localizedDescription)
                }
            }
            throw error
        }
    }

    private func verifyResult(_ plan: BrewPlan) throws -> BrewResult {
        let request = plan.request
        var state = try local.scan(allowEmpty: true)
        var note = ""
        let otherIDs = plan.inventory.versions.map(\.id).filter { $0 != request.current?.version }
        let missing = otherIDs.filter { state.version($0) == nil }
        if !missing.isEmpty || state.incomplete {
            note = "部分 PHP 未能重新识别，请检查版本列表。"
        }
        if request.action == .remove, let previous = request.current {
            guard !FileManager.default.fileExists(atPath: previous.binary),
                  !state.versions.contains(where: { BrewInstallation($0, in: brew)?.formula == previous.formula }) else {
                throw LocalError("Homebrew 执行结束，但仍检测到此配方的安装，请检查版本列表。")
            }
            let rack = brew.cellar.appendingPathComponent(previous.formula.name)
            if let older = try? FileManager.default.contentsOfDirectory(atPath: rack.path), !older.isEmpty {
                note += " Homebrew 仍保留以前的构建（" + older.sorted().joined(separator: "、") + "）。"
            }
            return BrewResult(inventory: state, focus: nil, note: note)
        }
        let development = request.item.release?.development == true ? state.version(request.version + "-dev") : nil
        guard let runtime = state.version(request.version) ?? development, let record = BrewInstallation(runtime, in: brew),
              record.formula == request.formula, record.keg == request.item.release?.keg else {
            throw LocalError("Homebrew 执行结束，但未识别到目标 PHP \(request.version)。请刷新并检查 Homebrew 记录。")
        }
        if plan.wasDefault, let old = request.current?.version, old != runtime.version {
            if local.defaultVersion == old {
                do { try local.changeDefault(runtime.version) }
                catch { throw LocalError("PHP 已升级，但默认版本更新失败。请手动设为默认。\n" + error.localizedDescription) }
                state.selected = local.defaultVersion
                state.warnings.removeAll { $0.hasPrefix("原默认版本 \(old) ") }
            } else { note = "操作期间终端默认设置已变化，已保留新设置。" }
        }
        if let old = request.current, let before = plan.inventory.version(old.version) {
            let lost = before.orderedModules.filter { $0.loaded && !$0.builtIn && runtime.modules[$0.id]?.loaded != true }
            if !lost.isEmpty { note += " 升级后未加载 " + lost.map(\.display).joined(separator: "、") + "。" }
        }
        return BrewResult(inventory: state, focus: runtime.id, note: note)
    }
}
