import Foundation

@main struct PackageTests {
    static func main() throws {
        do { try run() }
        catch { print("Failure:",error.localizedDescription); exit(1) }
    }
    static func run() throws {
        let fixture = try PackageFixture()
        defer { fixture.cleanup() }
        let app = fixture.backend
        let a = fixture.a, b = fixture.b
        var snapshot = try app.scan()
        func php(_ v: String) -> Runtime { snapshot.versions.first { $0.id == v }! }
        let original = try Data(contentsOf: php(a).ini!)
        let fm = FileManager.default
        let cache = fixture.root.appendingPathComponent("cache")
        try fm.createDirectory(at: cache, withIntermediateDirectories: false)
        func operate(_ version: String, _ name: String, _ action: PackageAction, _ release: String?, on: Bool = true,
                     override: URL? = nil) throws {
            try fixture.validate(snapshot)
            let request = PackageRequest(runtime: php(version), package: ExtensionPackage(name)!, action: action,
                                         release: release.map { PackageRelease(version: $0, stable: true) }, enable: on, exact: true)
            print(action.rawValue, version, name, release ?? "", on ? "enabled" : "disabled")
            fflush(stdout)
            snapshot = try app.manage(request, progress: { step, text in
                print("   ", step.rawValue, text); fflush(stdout)
            }, build: { builder in
                if let override { return override }
                let cached = cache.appendingPathComponent("\(version)-\(name)-\(builder.release.version).so")
                if !fm.fileExists(atPath: cached.path) { try fm.copyItem(at: builder.compile(), to: cached) }
                return cached
            })
            try fixture.validate(snapshot)
            if action == .remove { precondition(php(version).modules[name] == nil) }
            else { precondition(php(version).modules[name]?.loaded == on) }
        }
        func reject(_ expected: String, _ operation: () throws -> Void) throws {
            do { try operation() }
            catch {
                if error.localizedDescription.contains(expected) { print("Rejected:", expected); return }
                throw error
            }
            throw LocalError("Expected rejection: " + expected)
        }
        let old = "5.1.27", new = "5.1.28"
        // Never interpret a path, command flag or package constraint as a name or release.
        for bad in ["../tmp", "-i", "pdo sqlsrv", "apcu;uname", "x/redis", ""] {
            precondition(ExtensionPackage(bad) == nil)
        }
        let records = Data("""
        <a><p>APCu</p><r><v>5.3.0RC1</v><s>beta</s></r><r><v>5.1.27</v><s>stable</s></r>
        <r><v>5.1.28</v><s>stable</s></r><r><v>5.1.27</v><s>stable</s></r></a>
        """.utf8)
        let apcu = ExtensionPackage("apcu")!
        let choices = try PackageCatalog.decodeVersions(records, for: apcu)
        let stable = try PackageRelease.choose("", from: choices)
        let exact = try PackageRelease.choose("v5.1.27", from: choices)
        precondition(choices.count == 3 && stable.version == new && exact.version == old)
        try reject("不匹配") { _ = try PackageCatalog.decodeVersions(records, for: ExtensionPackage("xdebug")!) }
        try reject("完整版本号") { _ = try PackageRelease.choose("5.1.27/foo", from: choices) }
        try reject("没有版本") { _ = try PackageRelease.choose("5.9.0", from: choices) }
        let install = PackageRequest(runtime: php(b), package: apcu, action: .install, release: exact, enable: true, exact: true)
        var shared = snapshot
        let first = php(a)
        shared.versions[shared.versions.firstIndex { $0.id == a }!] = Runtime(
            version: a, php: first.php, ini: first.ini, directory: php(b).directory, config: first.config, modules: first.modules
        )
        try reject("共用") { _ = try install.checkTarget(in: shared) }
        shared.incomplete = true
        try reject("部分 PHP") { _ = try install.checkTarget(in: shared) }
        try reject("内置扩展") { try operate(b, "curl", .remove, nil) }
        let ini = php(b).config.directories[0].appendingPathComponent("ext-apcu.ini")
        let binary = php(b).directory.appendingPathComponent("apcu.so")
        let fail = php(b).directory.deletingLastPathComponent().appendingPathComponent("fail")
        try operate(b, "apcu", .install, old)
        precondition(php(b).modules["apcu"]?.version == old && php(a).modules["apcu"] == nil)
        try reject("已安装") { try operate(b, "apcu", .upgrade, old) }
        let link = cache.appendingPathComponent("shared-hardlink")
        try fm.linkItem(at: binary, to: link)
        try reject("不是独立") { try operate(b, "apcu", .remove, nil) }
        try fm.removeItem(at: link)
        try operate(a, "apcu", .install, "5.2.0")
        precondition(php(a).modules["apcu"]?.version == "5.2.0")
        let previous = try Data(contentsOf: binary)
        let config = try Data(contentsOf: ini)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ini.path)
        try reject("不一致") { try operate(b, "apcu", .upgrade, new, override: binary) }
        try Data().write(to: fail)
        try reject("已还原") { try operate(b, "apcu", .upgrade, new) }
        try reject("已还原") { try operate(b, "apcu", .remove, nil) }
        try fm.removeItem(at: fail)
        let saved = try Data(contentsOf: binary)
        let restored = try Data(contentsOf: ini)
        let permissions = try fm.attributesOfItem(atPath: ini.path)[.posixPermissions] as? NSNumber
        precondition(previous == saved && config == restored && permissions?.intValue == 0o600)
        try operate(b, "apcu", .upgrade, new)
        precondition(php(b).modules["apcu"]?.version == new)
        let fallback = PackageRequest(runtime: php(b), package: apcu, action: .upgrade, release: exact, enable: true, exact: false)
        try reject("降级") { _ = try app.manage(fallback, progress: { _, _ in }) }
        snapshot = try app.setExtension(php(b).modules["apcu"]!, in: php(b), enabled: false)
        try operate(b, "apcu", .upgrade, old, on: false)
        let reported = try app.probeBinary(binary, in: php(b), package: ExtensionPackage("apcu")!)
        precondition(reported == old)
        try operate(b, "apcu", .remove, nil)
        precondition(!fm.fileExists(atPath: ini.path) && !fm.fileExists(atPath: binary.path))
        precondition(php(a).modules["apcu"]?.version == "5.2.0")
        try Data().write(to: fail)
        try reject("已还原") { try operate(b, "apcu", .install, new) }
        try fm.removeItem(at: fail)
        precondition(!fm.fileExists(atPath: ini.path) && !fm.fileExists(atPath: binary.path))
        try operate(a, "apcu", .remove, nil)
        let intact = try Data(contentsOf: php(a).ini!)
        precondition(intact == original)
        try operate(b, "apcu", .install, old, on: false)
        precondition(!fm.fileExists(atPath: ini.path))
        try operate(b, "apcu", .remove, nil)
        try operate(a, "xdebug", .install, "3.5.3")
        let zend = try String(contentsOf: php(a).ini!, encoding: .utf8)
        precondition(zend.hasPrefix("zend_extension="))
        try operate(a, "xdebug", .remove, nil)
        let final = try Data(contentsOf: php(a).ini!)
        precondition(final == original)
        print("Package lifecycle checks passed.")
    }
}
