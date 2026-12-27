import Foundation

@main
struct Tests {
    static func main() throws {
        let live = LocalPHP()
        let data = try live.scan()
        print(data.versions.map { "\($0.version) Swoole \($0.swoole) loaded \($0.enabled)" })
        print(data.versions.map { ($0.id, $0.modules.count) })
        let php82 = data.versions.first { $0.id.hasPrefix("8.2.") }!
        let php85 = data.versions.first { $0.id.hasPrefix("8.5.") }!
        precondition(php82.swoole == "5.0.3" && php85.swoole == "6.3.3")
        for version in [php82, php85] {
            let redis = try live.execute(version.php.path, ["-r", #"echo phpversion("redis") ?: "";"#])
            precondition(version.modules["redis"]?.version == (redis.isEmpty ? nil : redis))
        }
        for version in data.versions {
            precondition(version.orderedModules.count == version.modules.count)
            precondition(version.modules["curl"]?.builtIn == true)
        }
        print(try live.info(php82, module: php82.modules["swoole"]!).prefix(110))
        let testURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("test-" + UUID().uuidString)
        let isolated = LocalPHP(home: testURL)
        try FileManager.default.createDirectory(at: isolated.script.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: testURL) }
        try FileManager.default.copyItem(at: live.script, to: isolated.script)
        try isolated.changeDefault(php85.id)
        precondition(isolated.defaultVersion == php85.id)
        try isolated.changeDefault(php82.id)
        precondition(isolated.defaultVersion == php82.id)
        try isolated.changeDefault(nil)
        precondition(isolated.defaultVersion == nil && live.defaultVersion == data.selected)
        print("Switch, reset and live default preservation OK")
    }
}
