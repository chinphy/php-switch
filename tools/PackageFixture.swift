import Foundation

/// Every writable target is in a freshly-created private directory. The real PHP
/// executables and compiler tools are used, never their live .ini or module paths.
struct PackageFixture {
    let root: URL
    let backend: LocalPHP
    let a: String
    let b: String

    init() throws {
        guard let tmp = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw LocalError("Missing tmp") }
        defer { free(tmp) }
        let temp = URL(fileURLWithPath: String(cString: tmp), isDirectory: true)
            .appendingPathComponent("PHP Package Tests " + UUID().uuidString)
        root = temp
        backend = LocalPHP(home: temp)
        let fm = FileManager.default
        let inventory = try LocalPHP().scan()
        guard let first = inventory.versions.first(where: { $0.id.hasPrefix("8.5.") }),
              let second = inventory.versions.first(where: { $0.id.hasPrefix("8.2.") }) else {
            throw LocalError("本机测试需要 PHP 8.5 和 8.2。")
        }
        a = first.id
        b = second.id
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: backend.script.deletingLastPathComponent(), withIntermediateDirectories: true)
        var script = "typeset -gA _PHP_SWITCH_SEEN\n"
        for runtime in [first, second] {
            let dir = temp.appendingPathComponent(runtime.id)
            let modules = dir.appendingPathComponent("modules")
            try fm.createDirectory(at: modules, withIntermediateDirectories: true)
            if runtime.id == second.id {
                try fm.createDirectory(at: dir.appendingPathComponent("conf.d"), withIntermediateDirectories: false)
            }
            let ini = "; Keep this comment\r\n[PHP]\r\nextension_dir=\"\(modules.path)\"\r\nmemory_limit=224M\r\n"
            try ini.write(to: dir.appendingPathComponent("php.ini"), atomically: true, encoding: .utf8)
            let wrapper = #"""
            #!/bin/zsh -f
            root="${0:A:h}"
            export PHPRC="$root/php.ini"
            if [[ -z "$PHP_INI_SCAN_DIR" ]]; then
              export PHP_INI_SCAN_DIR="$root/conf.d"
              if [[ -f "$root/fail" && "$*" == *PHP_SWITCH_OK* ]]; then
                echo "test postcheck fail"
                exit 2
              fi
            fi
            exec "\#(runtime.php.path)" "$@"
            """#
            let binary = dir.appendingPathComponent("php")
            try wrapper.write(to: binary, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
            for tool in ["php-config", "phpize"] {
                try fm.createSymbolicLink(at: dir.appendingPathComponent(tool),
                                          withDestinationURL: runtime.php.deletingLastPathComponent().appendingPathComponent(tool))
            }
            script += "_PHP_SWITCH_SEEN[\(runtime.id)]=\"$HOME/\(runtime.id)\"\n"
        }
        try script.write(to: backend.script, atomically: true, encoding: .utf8)
        try b.write(to: backend.script.deletingLastPathComponent().appendingPathComponent("default"), atomically: true, encoding: .utf8)
        do { try validate(backend.scan()) } catch { cleanup(); throw error }
    }
    func validate(_ inventory: Inventory) throws {
        guard inventory.versions.count == 2, inventory.selected == b else { throw LocalError("Missing PHP") }
        for v in inventory.versions {
            let base = root.appendingPathComponent(v.id).path + "/"
            guard v.ini?.path == base + "php.ini", v.directory.standardizedFileURL.path == URL(fileURLWithPath: base + "modules").standardizedFileURL.path,
                  v.config.files.allSatisfy({ $0.path.hasPrefix(base) }), v.config.directories.allSatisfy({ $0.path.hasPrefix(base) }),
                  v.modules.values.compactMap({ $0.edit?.file.path }).allSatisfy({ $0.hasPrefix(base) }) else {
                print(base, v.ini as Any, v.directory.path, v.config.files, v.config.directories, v.modules.values.compactMap { $0.edit?.file.path })
                throw LocalError("Refusing to test outside private PHP directories.")
            }
        }
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}
