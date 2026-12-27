import Foundation

/// An edit belongs to a particular PHP configuration, never to a shared .so.
struct IniEdit: Equatable {
    let file: URL
    let before: String?
    let after: String?
    let removedMode: Int?

    init(file: URL, before: String?, after: String?) {
        self.file = file
        self.before = before
        self.after = after
        if before != nil, after == nil,
           let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) {
            removedMode = (attributes[.posixPermissions] as? NSNumber)?.intValue
        } else { removedMode = nil }
    }
}

struct ExtensionConfig: Equatable {
    let main: URL?
    let scanned: [URL]
    let directories: [URL]
    var files: [URL] { (main.map { [$0] } ?? []) + scanned }

    private static let prefix = "; php-switch off | "
    private static let directive = try! NSRegularExpression(
        pattern: #"(?im)^(; php-switch off \| )?[ \t]*(?:zend_extension|extension)[ \t]*=[ \t]*(?:"([^"\r\n]+)"|'([^'\r\n]+)'|([^;\s"']+))[ \t]*(?:;[^\r\n]*)?$"#
    )
    private static func key(_ name: String) -> String {
        let key = name.lowercased()
        return key == "opcache" ? "zend opcache" : key
    }

    struct Entry {
        let url: URL
        let path: URL
        let off: Bool
        let position: Int
        let text: String
        let zend: Bool

        func replacingLoadLine(with binary: URL?, main: URL?) -> IniEdit {
            let source = text as NSString
            let range = source.lineRange(for: NSRange(location: position, length: 0))
            let replacement = binary.map { ExtensionConfig.loadLine($0.path, zend: zend) } ?? ""
            let body = source.replacingCharacters(in: range, with: replacement)
            return IniEdit(file: url, before: text, after: body.isEmpty && main != url ? nil : body)
        }

        var edit: IniEdit {
            let length = off ? ExtensionConfig.prefix.utf16.count : 0
            let result = (text as NSString).replacingCharacters(in: NSRange(location: position, length: length),
                                                                 with: off ? "" : ExtensionConfig.prefix)
            return IniEdit(file: url, before: text, after: result)
        }
    }

    func includes(_ file: URL) -> Bool {
        let actual = file.resolvingSymlinksInPath().path
        if files.contains(where: { $0.resolvingSymlinksInPath().path == actual }) { return true }
        return directories.contains { $0.resolvingSymlinksInPath().path == file.deletingLastPathComponent().resolvingSymlinksInPath().path }
    }

    func loadEntries(directory: URL) throws -> [String: [Entry]] {
        var entries: [String: [Entry]] = [:]
        for url in files {
            let text = try String(contentsOf: url, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in Self.directive.matches(in: text, range: range) {
                guard let value = (2...4).compactMap({ Range(match.range(at: $0), in: text) }).first else { continue }
                let token = String(text[value])
                let filename = token.lowercased().hasSuffix(".so") ? token : token + ".so"
                let path = filename.hasPrefix("/") ? URL(fileURLWithPath: filename) : directory.appendingPathComponent(filename)
                let name = path.deletingPathExtension().lastPathComponent
                let key = Self.key(name)
                let off = match.range(at: 1).location != NSNotFound
                let directive = (text as NSString).substring(with: match.range)
                let zend = directive.prefix { $0 != "=" }.lowercased().contains("zend_extension")
                entries[key, default: []].append(Entry(url: url, path: path, off: off,
                                                       position: match.range.location, text: text, zend: zend))
            }
        }

        return entries
    }

    static func isZend(_ name: String) -> Bool {
        ["opcache", "xdebug", "blackfire", "ioncube_loader"].contains(name.lowercased())
    }

    static func loadLine(_ token: String, zend: Bool) -> String {
        let kind = zend ? "zend_extension" : "extension"
        return "\(kind)=\"\(token)\"\n"
    }

    func adding(_ file: URL, trial: URL? = nil, zend: Bool? = nil, disabled: Bool = false) -> IniEdit? {
        let fm = FileManager.default
        let name = file.deletingPathExtension().lastPathComponent
        let line = (disabled ? Self.prefix : "") + Self.loadLine(trial?.path ?? file.lastPathComponent, zend: zend ?? Self.isZend(name))
        if let folder = directories.first(where: { fm.isWritableFile(atPath: $0.path) }) {
            for basename in ["ext-\(name).ini", "90-php-switch-\(name).ini"] {
                let config = folder.appendingPathComponent(basename)
                if (try? fm.attributesOfItem(atPath: config.path)) == nil {
                    return IniEdit(file: config, before: nil, after: line)
                }
            }
        }
        if let main, let contents = try? String(contentsOf: main, encoding: .utf8) {
            return IniEdit(file: main, before: contents, after: line + contents)
        }
        return nil
    }

    func populate(_ modules: inout [String: Module], directory: URL, builtins: Set<String>) {
        let fm = FileManager.default
        let binaries = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in binaries where file.pathExtension.lowercased() == "so" {
            let name = file.deletingPathExtension().lastPathComponent
            let key = Self.key(name)
            var module = modules[key] ?? Module(name: key == "zend opcache" ? "Zend OPcache" : name, version: nil)
            module.file = file
            modules[key] = module
        }

        let parsed = try? loadEntries(directory: directory)
        let entries = parsed ?? [:]
        for (key, found) in entries where modules[key] == nil {
            if let path = found.first?.path, fm.fileExists(atPath: path.path) {
                let name = path.deletingPathExtension().lastPathComponent
                modules[key] = Module(name: key == "zend opcache" ? "Zend OPcache" : name, version: nil)
            }
        }

        for (id, var m) in modules {
            defer { modules[id] = m }
            if builtins.contains(id) {
                m.builtIn = true
                m.locked = "内置扩展"
                continue
            }
            guard parsed != nil else { m.locked = "无法完整读取此版本的配置"; continue }
            let found = entries[id] ?? []
            let active = found.filter { !$0.off }
            if let entry = active.first ?? found.first {
                m.file = entry.path
                guard active.count <= 1, m.loaded == !entry.off, m.loaded || found.count == 1 else {
                    m.locked = "配置重复或与加载状态不一致，请检查 " + entry.url.lastPathComponent
                    continue
                }
                m.edit = entry.edit
            } else if !m.loaded, let file = m.file, file.lastPathComponent.range(
                of: #"^[A-Za-z0-9_][A-Za-z0-9_.+-]*\.so$"#, options: .regularExpression) != nil {
                m.edit = adding(file)
            }
            guard let edit = m.edit else {
                m.locked = "没有找到可安全修改的加载项"
                continue
            }
            if !Self.writable(edit) {
                m.edit = nil
                m.locked = "配置不可写或由链接共享"
            }
        }
    }

    static func writable(_ edit: IniEdit) -> Bool {
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: edit.file.deletingLastPathComponent().path) else { return false }
        guard let attrs = try? fm.attributesOfItem(atPath: edit.file.path) else { return edit.before == nil }
        return edit.before != nil && attrs[.type] as? FileAttributeType == .typeRegular &&
            (attrs[.referenceCount] as? NSNumber)?.intValue == 1 && fm.isWritableFile(atPath: edit.file.path)
    }
}
