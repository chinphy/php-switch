import Foundation

/// A Composer package name is not necessarily the module that it provides.
/// Hints are for discovery only. Packagist release metadata identifies the actual target.
enum PIEIndex {
    static let preferred = [
        "swoole": "swoole/swoole", "swow": "swow/swow-extension", "redis": "phpredis/phpredis",
        "apcu": "apcu/apcu", "xdebug": "xdebug/xdebug", "imagick": "imagick/imagick",
        "mongodb": "mongodb/mongodb-extension", "igbinary": "igbinary/igbinary", "msgpack": "msgpack/msgpack-php",
        "yaml": "pecl/yaml", "protobuf": "google/protobuf-ext", "memcached": "php-memcached/php-memcached",
        "sqlsrv": "microsoft/sqlsrv", "pdo_sqlsrv": "microsoft/pdo_sqlsrv", "xlswriter": "viest/xlswriter",
        "openswoole": "openswoole/ext-openswoole", "zip": "pecl/zip", "event": "osmanov/pecl-event"
    ]
    private static let aliases = Dictionary(uniqueKeysWithValues: preferred.map { ($1, $0) })

    static func valid(_ key: String) -> Bool {
        key.utf8.count <= 180 && !key.contains("..") && !key.contains(where: \.isWhitespace) &&
        key.range(of: #"^[a-z0-9][a-z0-9_.-]*/[a-z0-9][a-z0-9_.-]*$"#, options: .regularExpression) != nil
    }

    static func hint(for key: String) -> String {
        if let name = aliases[key] { return name }
        var name = key.split(separator: "/").last.map(String.init) ?? key
        if name.hasPrefix("ext-") { name.removeFirst(4) }
        if name.hasSuffix("-extension") { name.removeLast(10) }
        return name
    }

    static func names() async throws -> [String] {
        struct Index: Decodable { let packageNames: [String] }
        @Sendable func list(_ type: String) async throws -> [String] {
            let endpoint = URL(string: "https://packagist.org/packages/list.json?type=" + type)!
            return try JSONDecoder().decode(Index.self, from: await PackageCatalog.fetch(endpoint)).packageNames
        }
        async let modules = list("php-ext")
        async let zend = list("php-ext-zend")
        let keys = try await modules + zend
        return Set(keys.map { $0.lowercased() }.filter(valid)).sorted()
    }

    static func versions(_ key: String) async throws -> (ExtensionPackage, [PackageRelease]) {
        guard valid(key), let url = URL(string: "https://packagist.org/packages/" + key + ".json") else {
            throw LocalError("请指定完整的 PIE 包名，例如 phpredis/phpredis。")
        }
        return try decode(await PackageCatalog.fetch(url), for: key)
    }

    static func decode(_ data: Data, for key: String) throws -> (ExtensionPackage, [PackageRelease]) {
        // The full endpoint includes type and php-ext fields for each release.
        // Ignore dev branches and old versions that were published as libraries.
        guard valid(key), let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let package = root["package"] as? [String: Any],
              (package["name"] as? String)?.lowercased() == key,
              let versions = package["versions"] as? [String: [String: Any]] else {
            throw LocalError("PIE 发布记录与选中的包不匹配。")
        }
        var entries = [PackageRelease]()
        var identity: ExtensionPackage?
        for record in versions.values {
            guard let type = record["type"] as? String, ["php-ext", "php-ext-zend"].contains(type),
                  let raw = record["version"] as? String else { continue }
            let number = PackageRelease.clean(raw)
            guard PackageRelease.valid(number), !number.lowercased().contains("dev") else { continue }
            let options = record["php-ext"] as? [String: Any]
            let rawName = (options?["extension-name"] as? String)?.lowercased() ?? String(key.split(separator: "/")[1])
            let name = rawName.hasPrefix("ext-") ? String(rawName.dropFirst(4)) : rawName
            guard let ext = ExtensionPackage(name, pie: key, zend: type == "php-ext-zend") else { continue }
            if let identity, identity != ext {
                throw LocalError("这个 PIE 包的不同版本对应多个扩展，无法确认安装目标。")
            }
            identity = ext
            entries.append(PackageRelease(version: number, stable: number.allSatisfy { $0.isNumber || $0 == "." }))
        }
        guard let identity else { throw LocalError("此包没有 PIE 可用的扩展版本，请切换来源或选择其他包。") }
        return (identity, try PackageCatalog.sorted(entries))
    }
}
