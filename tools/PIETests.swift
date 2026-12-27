import Foundation

@main struct PIETests {
    static func main() async {
        do { try await run() }
        catch { print("Failed:", error.localizedDescription); exit(1) }
    }

    static func run() async throws {
        let fixture = try PackageFixture()
        defer { fixture.cleanup() }
        let backend = fixture.backend, a = fixture.a, b = fixture.b
        var inventory = try backend.scan()
        func runtime(_ id: String) -> Runtime { inventory.versions.first { $0.id == id }! }
        for unsafe in ["../bad/package", "foo", "org/--arg", "org/name:dev", "org/pkg;echo", "a//b"] {
            precondition(!PIEIndex.valid(unsafe))
        }
        let names = try await PackageCatalog.names(.pie)
        precondition(names.contains("phpredis/phpredis") && names.contains("xdebug/xdebug"))
        print("PIE catalog", names.count); fflush(stdout)
        let actions: [(String, String, String, String)] = [
            (b, "apcu/apcu", "apcu", "5.1.27"),
            (a, "phpredis/phpredis", "redis", "6.4.0"),
            (b, "apcu/apcu", "apcu", "5.1.28"),
            (a, "xdebug/xdebug", "xdebug", "3.5.3")
        ]
        for (php, key, id, version) in actions {
            try fixture.validate(inventory)
            let (package, choices) = try await PackageCatalog.versions(key, method: .pie)
            precondition(package.pieName == key && package.id == id && package.zend == (id == "xdebug"))
            let chosen = try PackageRelease.choose(version, from: choices)
            let action: PackageAction = runtime(php).modules[id] == nil ? .install : .upgrade
            let item = PackageRequest(runtime: runtime(php), package: package, action: action,
                                      release: chosen, enable: true, exact: true)
            inventory = try backend.manage(item) { stage, line in print(stage.rawValue, line); fflush(stdout) }
            try fixture.validate(inventory)
            precondition(runtime(php).modules[id]?.version == version && runtime(php == a ? b : a).modules[id] == nil)
            print("Verified", php, key, id, version); fflush(stdout)
        }
        for (php, id) in [(a,"xdebug"), (b,"apcu"), (a,"redis")] {
            try fixture.validate(inventory)
            let item = PackageRequest(runtime: runtime(php), package: ExtensionPackage(id)!, action: .remove,
                                      release: nil, enable: false, exact: false)
            inventory = try backend.manage(item, progress: { _, _ in })
            precondition(runtime(php).modules[id] == nil)
        }
        try fixture.validate(inventory)
        print("PIE lifecycle checks passed.")
    }
}
