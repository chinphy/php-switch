import Foundation

extension LocalPHP {
    func setExtension(_ module: Module, in runtime: Runtime, enabled: Bool) throws -> Inventory {
        guard module.loaded != enabled, let original = module.edit else {
            throw LocalError(module.locked ?? "该扩展的状态已经更改，请刷新。")
        }
        // Re-discover paths before each edit. Homebrew aliases and the CLI may have changed.
        let inventory = try scan()
        guard let target = inventory.versions.first(where: { $0.version == runtime.version }),
              target.php == runtime.php, target.config == runtime.config,
              let current = target.modules[module.id], current.loaded == module.loaded,
              let edit = current.edit, edit == original else {
            throw LocalError("PHP 配置已变化，请刷新后重试。")
        }
        if enabled, let other = ["swow": "swoole", "swoole": "swow"][module.id],
           let conflict = target.modules[other], conflict.loaded {
            throw LocalError("请先关闭 PHP \(target.version) 的 \(conflict.display)，再启用 \(module.display)。")
        }
        var expected = Set(target.modules.values.filter(\.loaded).map(\.id))
        if enabled { expected.insert(current.id) } else { expected.remove(current.id) }
        try validate(target, edit: edit, expected: expected)
        try edit.commit()
        do {
            try verify(target, expected: expected)
            let updated = try scan()
            guard let result = updated.versions.first(where: { $0.id == target.id }),
                  result.modules[current.id]?.loaded == enabled,
                  result.modules[current.id]?.edit != nil else {
                throw LocalError("重新读取时无法确认扩展状态。")
            }
            for previous in inventory.versions where previous.id != target.id {
                guard let now = updated.versions.first(where: { $0.id == previous.id }),
                      previous.modules.compactMapValues(\.version) == now.modules.compactMapValues(\.version) else {
                    throw LocalError("检测到 PHP \(previous.id) 的扩展状态发生变化。")
                }
            }
            return updated
        } catch {
            let problem = error.localizedDescription
            do { try edit.undo() }
            catch {
                throw LocalError("无法自动还原 \(edit.file.path)，请检查该文件。\n" + error.localizedDescription)
            }
            throw LocalError("验证失败，已还原原配置。\n" + problem)
        }
    }

    func validate(_ target: Runtime, edit: IniEdit, expected: Set<String>,
                  check: (name: String, version: String)? = nil) throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PHP-Switch-" + UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("conf.d")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let ini = root.appendingPathComponent("php.ini")
        func proposed(_ file: URL) throws -> Data {
            if file == edit.file { return Data((edit.after ?? "").utf8) }
            return try Data(contentsOf: file)
        }
        try (target.ini.map(proposed) ?? Data()).write(to: ini)
        var scanned = target.config.scanned
        if edit.before == nil {
            let position = scanned.firstIndex { $0.lastPathComponent > edit.file.lastPathComponent } ?? scanned.endIndex
            scanned.insert(edit.file, at: position)
        }
        for (index, file) in scanned.enumerated() {
            try proposed(file).write(to: folder.appendingPathComponent(String(format: "%06d.ini", index)))
        }
        try verify(target, expected: expected, args: ["-c", ini.path], env: ["PHP_INI_SCAN_DIR": folder.path], check: check)
    }

    func verify(_ runtime: Runtime, expected: Set<String>, args: [String] = [], env: [String: String] = [:],
                check: (name: String, version: String)? = nil) throws {
        let php = #"echo 'PHP_SWITCH_OK|' . PHP_VERSION . '|' . ($argv[1] === '' ? '' : phpversion($argv[1])) . '|' . implode('|', get_loaded_extensions());"#
        let output = try execute(runtime.php.path, args + ["-d", "display_startup_errors=1", "-d", "display_errors=stderr",
                                                        "-d", "log_errors=0", "-r", php, "--", check?.name ?? ""], environment: env, diagnostics: true)
        let prefix = "PHP_SWITCH_OK|\(runtime.version)|"
        guard output.hasPrefix(prefix) else {
            let warning = output.components(separatedBy: "PHP_SWITCH_OK|").first ?? ""
            throw LocalError(warning.isEmpty ? "PHP 未正常启动。" : String(warning.prefix(420)))
        }
        let result = output.dropFirst(prefix.count).split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        guard result.count == 2 else { throw LocalError("无法读取扩展清单。") }
        if let check, !PackageRelease.matches(check.version, String(result[0])) {
            throw LocalError("扩展实际版本与所选版本不一致，已停止。")
        }
        let actual = Set(result[1].lowercased().split(separator: "|").map(String.init))
        guard actual == expected else {
            let changes = actual.symmetricDifference(expected).sorted().joined(separator: ", ")
            throw LocalError("加载结果与预期不符，请检查扩展及依赖。涉及的扩展为 " + changes)
        }
    }
}

extension IniEdit {
    func commit() throws {
        guard ExtensionConfig.writable(self) else { throw LocalError("配置不可写或已变化，请刷新后重试。") }
        try replace(before, with: after)
    }

    func undo() throws {
        try replace(after, with: before)
    }

    // Install a complete file in one operation. Never overwrite a concurrent manual edit.
    func replace(_ current: String?, with next: String?) throws {
        let fm = FileManager.default
        let temp = file.deletingLastPathComponent().appendingPathComponent(".php-switch-\(UUID().uuidString).tmp")
        if let next {
            let mode = try current == nil ? (removedMode ?? 0o644) :
                (fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue ?? 0o600
            guard fm.createFile(atPath: temp.path, contents: Data(next.utf8), attributes: [.posixPermissions: mode]) else {
                throw LocalError("无法写入配置目录 " + file.deletingLastPathComponent().path)
            }
        }
        defer { try? fm.removeItem(at: temp) }
        if let current {
            guard try Data(contentsOf: file) == Data(current.utf8) else {
                throw LocalError("检测到外部修改，为保留你的更改已停止写入。")
            }
            if next != nil { _ = try fm.replaceItemAt(file, withItemAt: temp) }
            else { try fm.removeItem(at: file) }
        } else {
            // linkItem fails if another writer created the destination during validation.
            try fm.linkItem(at: temp, to: file)
        }
    }
}
