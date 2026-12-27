import Darwin
import Foundation

enum PackageAction: String {
    case install = "安装"
    case upgrade = "升级"
    case remove = "卸载"
}

struct PackageRequest {
    let runtime: Runtime
    let package: ExtensionPackage
    let action: PackageAction
    let release: PackageRelease?
    let enable: Bool
    let exact: Bool

    var current: Module? { runtime.modules[package.id] }
    var activeAfter: Bool {
        switch action {
        case .install: return enable
        case .upgrade: return current?.loaded == true
        case .remove: return false
        }
    }
    var destination: URL { current?.file ?? runtime.directory.appendingPathComponent(package.id + ".so") }
    var conflict: String? {
        guard let other = ["swoole": "swow", "swow": "swoole"][package.id],
              let module = runtime.modules[other], module.loaded else { return nil }
        return module.display
    }

    static func restriction(_ module: Module, in target: Runtime) -> String? {
        if let reason = module.locked { return reason }
        guard let file = module.file,
              file.lastPathComponent.lowercased() == module.id + ".so",
              file.deletingLastPathComponent().resolvingSymlinksInPath().path == target.directory.resolvingSymlinksInPath().path else {
            return "由 PHP 安装包或外部目录提供，仅支持启停"
        }
        guard ExtensionPackage(module.id) != nil else { return "没有匹配的扩展包" }
        return nil
    }

    func checkTarget(in inventory: Inventory) throws -> Runtime {
        guard let target = inventory.versions.first(where: { $0.id == runtime.id }),
              target.php == runtime.php, target.config == runtime.config, target.directory == runtime.directory else {
            throw LocalError("PHP 版本或配置目录已变化，请刷新后重试。")
        }
        guard !inventory.incomplete else {
            throw LocalError("部分 PHP 环境无法检查，暂时无法确认扩展目录独立。")
        }
        let id = package.id
        let existing = target.modules[id]
        if let existing, let reason = Self.restriction(existing, in: target) { throw LocalError(reason) }
        if action == .install {
            guard existing == nil && current == nil else { throw LocalError("该扩展已安装，请使用升级或更换版本。") }
        } else {
            guard let existing, let current, existing.file == current.file, existing.edit == current.edit,
                  existing.version == current.version else { throw LocalError("扩展已变化，请重新选择。") }
        }
        if action != .remove {
            guard let release, PackageRelease.valid(release.version) else { throw LocalError("请选择有效的扩展版本。") }
        }
        if activeAfter, let conflict {
            throw LocalError("PHP \(target.version) 已启用 \(conflict)。请先关闭它，或选择安装后暂不启用。")
        }
        let canonical = destination.resolvingSymlinksInPath().path
        for other in inventory.versions where other.id != runtime.id {
            if other.directory.resolvingSymlinksInPath().path == target.directory.resolvingSymlinksInPath().path ||
                other.modules.values.contains(where: { $0.file?.resolvingSymlinksInPath().path == canonical }) {
                throw LocalError("扩展文件与 PHP \(other.id) 共用，无法独立操作。")
            }
            let entries = try other.config.loadEntries(directory: other.directory)
            if entries.values.joined().contains(where: { $0.path.resolvingSymlinksInPath().path == canonical }) {
                throw LocalError("PHP \(other.id) 的配置也引用了该文件，已取消操作。")
            }
        }
        return target
    }
}

/// Snapshot the inode and its modification time so an external installer cannot
/// silently be overwritten during a long build.
private struct ModuleStamp: Equatable {
    let volume: UInt64
    let inode: UInt64
    let modified: Date
    let length: UInt64

    static func read(_ url: URL) throws -> Self? {
        let attrs: [FileAttributeKey: Any]
        do { attrs = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let e as CocoaError where e.code == .fileReadNoSuchFile || e.code == .fileNoSuchFile { return nil }
        guard attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.referenceCount] as? NSNumber)?.intValue == 1,
              let device = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let date = attrs[.modificationDate] as? Date,
              let bytes = attrs[.size] as? NSNumber else {
            throw LocalError("扩展文件是链接或不是独立的常规文件，无法替换。")
        }
        return Self(volume: device.uint64Value, inode: inode.uint64Value, modified: date, length: bytes.uint64Value)
    }
}

private struct PackagePlan {
    let item: PackageRequest
    let target: Runtime
    let stamp: ModuleStamp?
    let entry: ExtensionConfig.Entry?
    let edit: IniEdit?
    let expected: Set<String>

    init(_ request: PackageRequest, inventory: Inventory) throws {
        let target = try request.checkTarget(in: inventory)
        let path = request.destination
        let id = request.package.id
        let stamp = try ModuleStamp.read(path)
        guard (stamp == nil) == (request.action == .install) else {
            throw LocalError("目标文件已发生变化，请刷新扩展列表。")
        }
        let fm = FileManager.default
        let folder = target.directory
        guard fm.isWritableFile(atPath: folder.path) ||
                (!fm.fileExists(atPath: folder.path) && fm.isWritableFile(atPath: folder.deletingLastPathComponent().path)) else {
            throw LocalError("无法写入扩展目录 " + folder.path)
        }
        let entries = try target.config.loadEntries(directory: folder)[id] ?? []
        guard entries.count <= 1,
              entries.first.map({ $0.path.resolvingSymlinksInPath().path == path.resolvingSymlinksInPath().path }) ?? true,
              entries.first?.off != false || request.current?.loaded == true else {
            throw LocalError("检测到重复或失效的 \(id) 加载配置，请先检查 php.ini 和 conf.d。")
        }
        let entry = entries.first
        let edit: IniEdit?
        switch request.action {
        case .install:
            let requiresMarker = request.package.zend != ExtensionConfig.isZend(id) && entry == nil
            if let entry, entry.zend != request.package.zend {
                throw LocalError("已有加载方式与所选扩展类型不一致，请先检查 PHP 配置。")
            }
            if request.enable { edit = entry?.edit ?? target.config.adding(path, zend: request.package.zend) }
            else if requiresMarker { edit = target.config.adding(path, zend: request.package.zend, disabled: true) }
            else { edit = nil }
            if (request.enable || requiresMarker) && edit == nil { throw LocalError("找不到可用的 PHP 加载配置。") }
        case .upgrade:
            edit = nil // keep the original directive, path, order and enabled state
        case .remove:
            edit = entry?.replacingLoadLine(with: nil, main: target.ini)
        }
        if let edit {
            guard ExtensionConfig.writable(edit) else { throw LocalError("加载配置不可写或指向链接。") }
            guard !inventory.versions.contains(where: { $0.id != target.id && $0.config.includes(edit.file) }) else {
                throw LocalError("其他 PHP 版本也在使用此配置文件，已停止。")
            }
        }
        var expected = Set(target.modules.values.filter(\.loaded).map(\.id))
        if request.activeAfter { expected.insert(id) } else { expected.remove(id) }
        self.item = request
        self.target = target
        self.stamp = stamp
        self.entry = entry
        self.edit = edit
        self.expected = expected
    }

    var versionCheck: (name: String, version: String)? {
        guard item.activeAfter, let release = item.release else { return nil }
        return (item.package.id, release.version)
    }

    func preflight(_ local: LocalPHP, artifact: URL?) throws {
        if let artifact, let release = item.release {
            if item.activeAfter {
                guard let test = entry?.replacingLoadLine(with: artifact, main: target.ini) ??
                        target.config.adding(item.destination, trial: artifact, zend: item.package.zend) else {
                    throw LocalError("无法生成临时验证配置。")
                }
                try local.validate(target, edit: test, expected: expected, check: versionCheck)
            } else {
                let version = try local.probeBinary(artifact, in: target, package: item.package)
                guard PackageRelease.matches(version, release.version) else {
                    throw LocalError("编译产物实际版本为 \(version)，与所选版本不符。")
                }
            }
        } else if let edit {
            try local.validate(target, edit: edit, expected: expected)
        } else {
            try local.verify(target, expected: expected)
        }
    }

    func verifyResult(_ local: LocalPHP, previous: Inventory) throws -> Inventory {
        try local.verify(target, expected: expected, check: versionCheck)
        let after = try local.scan()
        guard let updated = after.versions.first(where: { $0.id == target.id }),
              updated.php == target.php, updated.directory == target.directory else {
            throw LocalError("操作后无法识别原 PHP 环境。")
        }
        let id = item.package.id
        if item.action == .remove {
            guard updated.modules[id] == nil, try ModuleStamp.read(item.destination) == nil else {
                throw LocalError("卸载后仍检测到该扩展。")
            }
        } else {
            guard let found = updated.modules[id], found.loaded == item.activeAfter, found.edit != nil,
                  found.file?.resolvingSymlinksInPath().path == item.destination.resolvingSymlinksInPath().path else {
                throw LocalError("扩展的文件位置或启用状态与预期不符。")
            }
        }
        for runtime in previous.versions {
            guard let current = after.versions.first(where: { $0.id == runtime.id }) else {
                throw LocalError("无法再次验证 PHP \(runtime.id)。")
            }
            func otherModules(_ value: Runtime) -> [String: String] {
                value.modules.filter { value.id != target.id || $0.key != id }.mapValues { $0.version ?? "disabled" }
            }
            guard otherModules(runtime) == otherModules(current) else {
                throw LocalError("PHP \(runtime.id) 的其他扩展发生了变化。")
            }
        }
        return after
    }
}

private extension PackagePlan {
    /// Keep the old binary next to the destination until both PHP and the
    /// re-scanned inventory agree. macOS rename swaps never overwrite a live inode.
    func commit(_ local: LocalPHP, artifact: URL?, previous: Inventory) throws -> Inventory {
        let fm = FileManager.default
        let path = item.destination
        let folder = path.deletingLastPathComponent()
        let temp = folder.appendingPathComponent(".php-switch-\(UUID().uuidString).part")
        let created = !fm.fileExists(atPath: folder.path)
        if created { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
        var success = false
        var keepBackup = false
        defer {
            if !keepBackup { try? fm.removeItem(at: temp) }
            if created && !success { _ = rmdir(folder.path) }
        }
        if let artifact {
            try fm.copyItem(at: artifact, to: temp)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temp.path)
        }
        let newStamp = try ModuleStamp.read(temp)
        func move(_ source: URL, to destination: URL, swap: Bool = false) throws {
            let flags = UInt32(swap ? RENAME_SWAP : RENAME_EXCL)
            guard renamex_np(source.path, destination.path, flags) == 0 else {
                let reason = String(cString: strerror(errno))
                throw LocalError("无法更新 \(path.lastPathComponent)。\(reason)")
            }
        }
        var moved = false
        var modifiedINI = false
        do {
            guard try ModuleStamp.read(path) == stamp else { throw LocalError("扩展文件已被外部修改。") }
            if item.action == .remove {
                if let edit { try edit.commit(); modifiedINI = true }
                try move(path, to: temp)
            } else {
                try move(temp, to: path, swap: item.action == .upgrade)
            }
            moved = true
            if item.action == .install, let edit { try edit.commit(); modifiedINI = true }
            let verified = try verifyResult(local, previous: previous)
            success = true
            return verified
        } catch {
            let problem = error.localizedDescription
            do {
                if moved {
                    guard try ModuleStamp.read(path) == newStamp else {
                        throw LocalError("目标文件在验证期间被外部修改。")
                    }
                    if item.action == .install, modifiedINI { try edit?.undo() }
                    switch item.action {
                    case .install: try move(path, to: temp)
                    case .upgrade: try move(temp, to: path, swap: true)
                    case .remove: try move(temp, to: path)
                    }
                }
                if item.action == .remove, modifiedINI { try edit?.undo() }
            } catch {
                keepBackup = fm.fileExists(atPath: temp.path)
                let location = keepBackup ? "\n保留文件位于 \(temp.path)" : ""
                throw LocalError("自动恢复未完成，请检查 \(path.path)。\(location)\n\(error.localizedDescription)")
            }
            if !moved && !modifiedINI { throw LocalError(problem) }
            throw LocalError("验证未通过，已还原扩展和配置。\n" + problem)
        }
    }
}

extension LocalPHP {
    func probeBinary(_ path: URL, in runtime: Runtime, package: ExtensionPackage) throws -> String {
        let kind = package.zend ? "zend_extension" : "extension"
        let code = #"echo phpversion($argv[1]) ?: '';"#
        let value = try execute(runtime.php.path, ["-n", "-d", "display_startup_errors=1", "-d", "log_errors=0",
                                                  "-d", kind + "=" + path.path, "-r", code, "--", package.id], diagnostics: true)
        guard PackageRelease.valid(value) else {
            throw LocalError("独立试加载 \(package.label) 失败，请检查 PHP 版本和依赖。\n" + String(value.prefix(360)))
        }
        return value
    }

    func manage(_ item: PackageRequest, progress: @escaping PackageProgress,
                build: (PackageBuild) throws -> URL = { try $0.compile() }) throws -> Inventory {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("PHPSwitch-" + UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        progress(.inspect, "PHP " + item.runtime.id + " · " + item.package.label)
        try Task.checkCancellation()
        let initial = try scan()
        let plan = try PackagePlan(item, inventory: initial)
        var artifact: URL?
        if let release = item.release, item.action != .remove {
            if item.action == .upgrade {
                let old = item.current?.version ?? (try? probeBinary(item.destination, in: plan.target, package: item.package))
                if let old {
                    let compare = try execute(plan.target.php.path, ["-n", "-r", "echo version_compare($argv[1], $argv[2]);",
                                                                     "--", release.version, old])
                    if compare == "0" { throw LocalError("已安装 \(item.package.label) \(old)，无需更改。") }
                    if compare == "-1" && !item.exact { throw LocalError("当前版本高于稳定版。要降级，请明确选择版本号。") }
                } else if !item.exact {
                    throw LocalError("无法读取现有扩展的版本，请明确选择要安装的版本号。")
                }
            }
            let builder = PackageBuild(target: plan.target, package: item.package, release: release, root: work, report: progress)
            artifact = try build(builder)
        } else if item.action != .remove {
            throw LocalError("缺少目标版本。")
        }
        try Task.checkCancellation()
        progress(.validate, "确认版本、加载状态和其他 PHP 环境")
        let before = try scan()
        let refreshed = try PackagePlan(item, inventory: before)
        guard plan.stamp == refreshed.stamp, plan.edit == refreshed.edit, plan.expected == refreshed.expected else {
            throw LocalError("构建期间检测到其他更改，未覆盖现有配置。请刷新后重试。")
        }
        try refreshed.preflight(self, artifact: artifact)
        try Task.checkCancellation()
        progress(.commit, "正在检查 PHP " + refreshed.target.version)
        return try refreshed.commit(self, artifact: artifact, previous: before)
    }
}
