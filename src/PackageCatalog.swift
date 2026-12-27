import Foundation

struct PackageRelease: Hashable, Identifiable {
    let version: String
    let stable: Bool
    var id: String { version }

    static func clean(_ raw: String) -> String {
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.lowercased().hasPrefix("v") ? String(v.dropFirst()) : v
    }

    static func valid(_ text: String) -> Bool {
        text.range(of: #"^[0-9]+(?:\.[0-9]+){1,3}(?:[-.]?[a-zA-Z]+(?:[.-]?[0-9]+)*)?$"#,
                   options: .regularExpression) != nil && text.utf8.count <= 48 &&
        !text.contains(where: \.isWhitespace)
    }

    static func matches(_ lhs: String, _ rhs: String) -> Bool {
        clean(lhs).lowercased().replacingOccurrences(of: "-", with: "") ==
            clean(rhs).lowercased().replacingOccurrences(of: "-", with: "")
    }

    static func choose(_ requested: String, from releases: [Self]) throws -> Self {
        if requested.isEmpty {
            guard let found = releases.first(where: \.stable) else {
                throw LocalError("没有可用的稳定版，请选择一个具体版本。")
            }
            return found
        }
        let value = clean(requested)
        guard valid(value) else { throw LocalError("请输入完整版本号，例如 5.0.3。") }
        guard let exact = releases.first(where: { matches($0.version, value) }) else {
            throw LocalError("发布列表中没有版本 \(value)，请重新选择。")
        }
        return exact
    }
}

enum PackageSource: String, CaseIterable {
    case pecl = "PECL"
    case pie = "PIE"
    var popular: [String] {
        let names = ["swoole", "redis", "xdebug", "apcu", "swow", "imagick", "mongodb", "igbinary", "msgpack", "yaml", "protobuf", "memcached", "sqlsrv", "pdo_sqlsrv", "xlswriter"]
        return self == .pecl ? names.filter { $0 != "swow" } : names.compactMap { PIEIndex.preferred[$0] }
    }

    func hint(for key: String) -> String {
        self == .pie ? PIEIndex.hint(for: key) : key
    }
}

struct ExtensionPackage: Hashable, Identifiable {
    let id: String
    let pieName: String?
    let zend: Bool
    var source: String { pieName.map { "PIE · " + $0 } ?? "PECL · pecl.php.net" }
    var label: String {
        switch id {
        case "redis": return "Redis"
        case "apcu": return "APCu"
        case "xdebug": return "Xdebug"
        case "swoole": return "Swoole"
        case "swow": return "Swow"
        case "mongodb": return "MongoDB"
        case "imagick": return "Imagick"
        default: return id
        }
    }
    init?(_ raw: String, pie: String? = nil, zend: Bool? = nil) {
        if let pie, !PIEIndex.valid(pie) { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard name.range(of: #"^[a-z][a-z0-9_+-]{0,62}$"#, options: .regularExpression) != nil else { return nil }
        id = name
        self.pieName = pie
        self.zend = zend ?? ExtensionConfig.isZend(name)
    }
    var releasesURL: URL {
        return URL(string: "https://pecl.php.net/rest/r/\(id)/allreleases.xml")!
    }
}

private final class PECLIndex: NSObject, XMLParserDelegate {
    private var field = ""
    private var version = ""
    var packages = [String]()
    var releases = [PackageRelease]()

    func parse(_ data: Data) throws {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = self
        guard parser.parse() else { throw LocalError("PECL 返回的列表不完整，请重试。") }
    }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        field = ""
        if elementName == "r" { version = "" }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { field += string }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        let value = field.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName {
        case "p": if let package = ExtensionPackage(value) { packages.append(package.id) }
        case "v": version = value
        case "s" where PackageRelease.valid(version):
            releases.append(PackageRelease(version: version, stable: value == "stable"))
        default: break
        }
    }
}

enum PackageCatalog {
    static func fetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("PHP-Switch-macOS/2.0", forHTTPHeaderField: "User-Agent")
        let (body, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.scheme == "https", http.statusCode == 200 else {
            if (response as? HTTPURLResponse)?.statusCode == 404 { throw LocalError("找不到此扩展，请检查扩展名。") }
            throw LocalError("暂时无法获取扩展列表，请检查网络后重试。")
        }
        guard body.count < 8_000_000 else { throw LocalError("扩展列表异常，请稍后重试。") }
        return body
    }

    static func names(_ method: PackageSource = .pecl) async throws -> [String] {
        if method == .pie { return try await PIEIndex.names() }
        let index = PECLIndex()
        try index.parse(await fetch(URL(string: "https://pecl.php.net/rest/p/packages.xml")!))
        return Array(Set(index.packages)).sorted()
    }

    static func versions(_ key: String, method: PackageSource) async throws -> (ExtensionPackage, [PackageRelease]) {
        if method == .pie { return try await PIEIndex.versions(key) }
        guard let package = ExtensionPackage(key) else { throw LocalError("无效的 PECL 扩展名。") }
        return (package, try decodeVersions(await fetch(package.releasesURL), for: package))
    }

    static func decodeVersions(_ content: Data, for package: ExtensionPackage) throws -> [PackageRelease] {
        let index = PECLIndex()
        try index.parse(content)
        guard index.packages.first == package.id else { throw LocalError("下载的版本列表与所选扩展不匹配。") }
        return try sorted(index.releases)
    }

    static func sorted(_ entries: [PackageRelease]) throws -> [PackageRelease] {
        guard !entries.isEmpty else { throw LocalError("此扩展没有可用的版本记录。") }
        var seen = Set<String>()
        return entries.filter { seen.insert($0.id.lowercased()).inserted }.sorted {
            if $0.stable != $1.stable { return $0.stable }
            return $0.version.compare($1.version, options: [.numeric, .caseInsensitive]) == .orderedDescending
        }
    }
}
