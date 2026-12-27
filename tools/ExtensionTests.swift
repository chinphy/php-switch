import Foundation

/// Runs the installed PHP binaries against temporary copies of their configuration.
struct Fixture {
    let root: URL
    let local: LocalPHP
    let primary: String
    let secondary: String
    init() throws {
        guard let temp = realpath(FileManager.default.temporaryDirectory.path, nil) else { throw LocalError("找不到测试目录") }
        defer { free(temp) }
        let home = URL(fileURLWithPath: String(cString: temp), isDirectory: true).appendingPathComponent("PHP switch tests " + UUID().uuidString)
        root = home
        local = LocalPHP(home: home)
        let fm = FileManager.default
        let inventory = try LocalPHP().scan()
        guard let a = inventory.versions.first(where: { $0.id.hasPrefix("8.5.") }),
              let b = inventory.versions.first(where: { $0.id.hasPrefix("8.2.") }) else { throw LocalError("需要本机的 PHP 8.5 和 8.2") }
        primary = a.id
        secondary = b.id
        try fm.createDirectory(at: local.script.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var script = "typeset -gA _PHP_SWITCH_SEEN\n"
        for v in [a, b] {
            let dir = home.appendingPathComponent(v.id)
            let scan = dir.appendingPathComponent("conf.d")
            try fm.createDirectory(at: scan, withIntermediateDirectories: true)
            try Data(contentsOf: v.ini!).write(to: dir.appendingPathComponent("php.ini"))
            for file in v.config.scanned {
                try Data(contentsOf: file).write(to: scan.appendingPathComponent(file.lastPathComponent))
            }
            let wrapper = #"""
            #!/bin/zsh -f
            root="${0:A:h}"
            export PHPRC="$root/php.ini"
            if [[ -z "$PHP_INI_SCAN_DIR" ]]; then
              export PHP_INI_SCAN_DIR="$root/conf.d"
              if [[ -f "$root/fail" && "$*" == *PHP_SWITCH_OK* ]]; then
                echo "simulated post-write failure"
                exit 2
              fi
            fi
            exec "\#(v.php.path)" "$@"
            """#
            let binary = dir.appendingPathComponent("php")
            try wrapper.write(to: binary, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
            script += "_PHP_SWITCH_SEEN[\(v.id)]=\"$HOME/\(v.id)\"\n"
        }
        #if UI_TEST
        let realScript = try String(contentsOf: LocalPHP().script, encoding: .utf8)
        script = realScript.components(separatedBy: "\nphp-switch _auto ").first! +
            "\n_php_switch_discover() {\n_PHP_SWITCH_SEEN=()\n" +
            script.replacingOccurrences(of: "typeset -gA _PHP_SWITCH_SEEN\n", with: "") + "\n}\n_php_switch_discover\n"
        #endif
        try script.write(to: local.script, atomically: true, encoding: .utf8)
        try b.id.write(to: local.script.deletingLastPathComponent().appendingPathComponent("default"), atomically: true, encoding: .utf8)
        do {
            let state = try local.scan()
            try check(state)
            // The live PHP may have Redis enabled or disabled. Establish the
            // contrasting initial states only in our private configuration copies.
            if let secondary = state.version(b.id), let redis = secondary.modules["redis"], redis.loaded {
                try check(local.setExtension(redis, in: secondary, enabled: false))
            }
        } catch { cleanup(); throw error }
    }
    func check(_ snapshot: Inventory) throws {
        guard snapshot.versions.count == 2 else { throw LocalError("Incomplete test environment") }
        for v in snapshot.versions {
            guard v.ini?.path == root.appendingPathComponent(v.id).appendingPathComponent("php.ini").path,
                  v.modules.values.compactMap({ $0.edit?.file.path }).allSatisfy({ $0.hasPrefix(root.path + "/") }) else {
                print("Test path check", root.path, v.ini?.path ?? "nil", v.modules.values.compactMap { $0.edit?.file.path }); fflush(stdout)
                throw LocalError("Test configuration escaped sandbox")
            }
        }
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

#if !UI_TEST
@main
struct ExtensionTests {
    static func main() throws {
        let box = try Fixture()
        defer { box.cleanup() }
        let a = box.primary, b = box.secondary
        var inventory = try box.local.scan()
        func item(_ id: String) -> Runtime { inventory.versions.first { $0.id == id }! }
        func state(_ id: String, _ ext: String) -> Module { item(id).modules[ext]! }
        func set(_ id: String, _ ext: String, _ value: Bool) throws {
            try box.check(inventory)
            inventory = try box.local.setExtension(state(id, ext), in: item(id), enabled: value)
            precondition(state(id, ext).loaded == value && box.local.defaultVersion == b)
            print("OK", id, ext, value)
            fflush(stdout)
        }
        let baseA = try Data(contentsOf: item(a).ini!)
        let baseB = try Data(contentsOf: item(b).ini!)
        let iniB = state(b, "swoole").edit!.file
        let original = try Data(contentsOf: iniB)
        precondition(state(a, "zend opcache").edit == nil && state(b, "zend opcache").edit != nil)
        precondition(state(b, "curl").edit == nil && state(a, "intl").edit == nil)
        try set(a, "swoole", false)
        precondition(state(b, "swoole").loaded && state(a, "redis").loaded)
        try set(a, "swoole", true)
        try set(b, "swoole", false)
        precondition(state(a, "swoole").loaded)
        try set(b, "swoole", true)
        for key in ["zend opcache", "intl"] {
            try set(b, key, false)
            precondition(state(a, key).loaded)
            try set(b, key, true)
        }
        try set(b, "redis", true)
        try set(b, "redis", false)
        precondition(state(a, "redis").loaded)
        let shared = item(a).config.directories.first!.appendingPathComponent("shared.ini")
        try FileManager.default.createSymbolicLink(at: shared, withDestinationURL: state(b, "redis").edit!.file)
        inventory = try box.local.scan()
        guard state(b, "redis").edit == nil, state(b, "redis").locked?.contains("共用") == true else {
            throw LocalError("Shared configuration must be read-only")
        }
        print("Protected: shared configuration")
        try FileManager.default.removeItem(at: shared)
        inventory = try box.local.scan()
        try set(a, "redis", false)
        try set(a, "redis", true)
        func expectError(_ id: String, _ key: String, _ description: String) throws {
            do {
                try set(id, key, !state(id, key).loaded)
                throw LocalError("Unexpected success")
            } catch {
                guard error.localizedDescription.contains(description) else { throw error }
                print("Protected:", description)
            }
        }
        try expectError(b, "swow", "请先关闭")
        let fail = item(a).ini!.deletingLastPathComponent().appendingPathComponent("fail")
        try Data().write(to: fail)
        try expectError(a, "redis", "已还原")
        try FileManager.default.removeItem(at: fail)
        let savedA = try Data(contentsOf: item(a).ini!)
        let savedB = try Data(contentsOf: item(b).ini!)
        let savedS = try Data(contentsOf: iniB)
        precondition(savedA == baseA && savedB == baseB && savedS == original)
        try (original + Data("\n; new config\n".utf8)).write(to: iniB)
        try expectError(b, "swoole", "已变化")
        let extra = iniB.deletingLastPathComponent().appendingPathComponent("ext-broken.ini")
        try "; php-switch off | extension=\"/does/not/exist/redis.so\"\n".write(to: extra, atomically: true, encoding: .utf8)
        let redis = state(b, "redis").edit!.file
        try FileManager.default.removeItem(at: redis)
        inventory = try box.local.scan()
        let prior = try Data(contentsOf: extra)
        try expectError(b, "redis", "Unable to load")
        let after = try Data(contentsOf: extra)
        precondition(after == prior)
        print("All extension tests passed")
    }
}
#endif
