import Foundation

/// Illustrative versions only. The preview and navigation tests use a backend
/// without a php-switch script. There is no writable PHP installation behind it.
enum NavigationFixture {
    static let ids = ["8.6.0", "8.5.4", "8.4.18", "8.3.29", "8.2.31", "8.1.34", "8.0.30",
                      "7.4.33", "7.3.33", "7.2.34", "7.1.33", "7.0.33", "5.6.40", "5.5.38"]
    static func inventory(from live: Inventory, selected: String? = "8.2.31") -> Inventory {
        let items = ids.enumerated().map { index, version -> Runtime in
            if let real = live.version(version) { return real }
            let base = live.versions[index % live.versions.count]
            var modules = base.modules
            modules["swoole"] = nil
            let minor = version.split(separator: ".").prefix(2).joined(separator: ".")
            return Runtime(version: version,
                           php: URL(fileURLWithPath: "/opt/homebrew/opt/php@" + minor + "/bin/php"),
                           ini: base.ini, directory: base.directory, config: base.config, modules: modules)
        }
        return Inventory(versions: items, selected: selected)
    }
    static var backend: LocalPHP {
        let local = LocalPHP(home: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        precondition(!FileManager.default.fileExists(atPath: local.script.path))
        return local
    }
}
