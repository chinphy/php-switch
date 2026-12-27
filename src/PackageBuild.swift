import Foundation
import Darwin

enum PackageStep: String, CaseIterable {
    case inspect = "检查 PHP 和扩展目录"
    case fetch = "下载指定版本"
    case configure = "准备编译环境"
    case build = "编译扩展"
    case validate = "在临时配置中试加载"
    case commit = "更新文件并验证"
}

typealias PackageProgress = @Sendable (PackageStep, String) -> Void

/// Executes only fixed tools with separate arguments. Nothing runs "make install".
struct PackageBuild {
    let target: Runtime
    let package: ExtensionPackage
    let release: PackageRelease
    let root: URL
    let report: PackageProgress
    private let fm = FileManager.default

    private var bin: URL { target.php.deletingLastPathComponent() }
    private var config: URL { bin.appendingPathComponent("php-config").resolvingSymlinksInPath() }
    private var phpize: URL { bin.appendingPathComponent("phpize").resolvingSymlinksInPath() }
    private var brew: String { bin.path.hasPrefix("/usr/local/") ? "/usr/local" : "/opt/homebrew" }

    private var environment: [String: String] {
        let home = root.appendingPathComponent("home").path
        let dependencies = ["openssl@3", "pcre2", "brotli", "curl", "libpq", "libxml2", "unixodbc", "icu4c"]
            .map { brew + "/opt/" + $0 }.filter { fm.fileExists(atPath: $0) }
        var result = [
            "HOME": home,
            "TMPDIR": root.path + "/tmp/",
            "PATH": bin.path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_ANALYTICS": "1",
            "PIE_WORKING_DIRECTORY": root.path + "/pie",
            "COMPOSER_HOME": home + "/.composer",
            "LANG": "en_US.UTF-8",
            "PKG_CONFIG_PATH": (dependencies.map { $0 + "/lib/pkgconfig" } + [brew + "/lib/pkgconfig"]).joined(separator: ":"),
            "CPPFLAGS": (dependencies.map { "-I" + $0 + "/include" } + ["-idirafter " + brew + "/include"]).joined(separator: " "),
            "LDFLAGS": (dependencies.map { "-L" + $0 + "/lib" } + ["-L" + brew + "/lib"]).joined(separator: " ")
        ]
        for key in ["HTTPS_PROXY", "https_proxy", "NO_PROXY", "no_proxy", "SSL_CERT_FILE", "CURL_CA_BUNDLE"] {
            result[key] = ProcessInfo.processInfo.environment[key]
        }
        return result
    }

    func compile() throws -> URL {
        try Task.checkCancellation()
        guard PackageRelease.valid(release.version) else { throw LocalError("扩展版本号无效。") }
        guard fm.isExecutableFile(atPath: config.path), fm.isExecutableFile(atPath: phpize.path) else {
            throw LocalError("PHP \(target.version) 缺少 php-config 或 phpize，请检查 \(bin.path)。")
        }
        for dir in ["home", "tmp", "source", "pie"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: false)
        }
        let version = try run(config.path, ["--version"], timeout: 15)
        guard version == target.version else { throw LocalError("php-config 对应 PHP \(version)，与目标 PHP \(target.version) 不一致。") }
        let jobs = String(min(8, max(1, ProcessInfo.processInfo.activeProcessorCount - 1)))
        if let name = package.pieName { return try buildPIE(name, jobs: jobs) }
        let tag = package.id + "-" + release.version
        report(.fetch, "PECL · " + tag)
        let archive = root.appendingPathComponent("package.tgz")
        try run("/usr/bin/curl", ["-q", "--silent", "--show-error", "--fail", "--location",
                                  "--proto", "=https", "--proto-redir", "=https", "--connect-timeout", "12",
                                  "--max-time", "180", "--retry", "1", "--max-filesize", "134217728",
                                  "--output", archive.path, "https://pecl.php.net/get/" + tag + ".tgz"], timeout: 380)
        let files = try run("/usr/bin/tar", ["-tzf", archive.path], timeout: 40)
        let names = files.split(separator: "\n")
        guard !names.isEmpty, names.allSatisfy({ path in
            !path.hasPrefix("/") && !path.split(separator: "/").contains("..")
        }) else { throw LocalError("发布包包含无效路径，已停止解包。") }
        let source = root.appendingPathComponent("source")
        try run("/usr/bin/tar", ["-xzf", archive.path, "--no-same-owner", "-C", source.path], timeout: 90)
        let folders = try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil)
        guard let folder = folders.first(where: {
            $0.lastPathComponent.lowercased() == tag.lowercased() &&
            $0.resolvingSymlinksInPath().deletingLastPathComponent().path == source.resolvingSymlinksInPath().path &&
            fm.fileExists(atPath: $0.appendingPathComponent("config.m4").path)
        }) else { throw LocalError("发布包中未找到匹配的 config.m4 源码目录。") }

        report(.configure, "PHP \(target.version) · phpize")
        try run(phpize.path, [], in: folder, timeout: 120)
        var flags = ["--with-php-config=" + config.path]
        if package.id == "swoole" {
            let options = try String(contentsOf: folder.appendingPathComponent("config.m4"), encoding: .utf8)
            if options.contains("--enable-openssl") { flags.append("--enable-openssl") }
            if release.version.hasPrefix("5.") && options.contains("--enable-swoole-curl") && target.modules["curl"]?.loaded == true {
                flags.append("--enable-swoole-curl")
            }
        }
        report(.configure, "PHP \(target.version) · configure")
        try run("/bin/sh", ["./configure"] + flags, in: folder, timeout: 300)
        report(.build, "PHP \(target.version) · make -j\(jobs)")
        try run("/usr/bin/make", ["-j" + jobs], in: folder, timeout: 1800)
        return try artifact(in: folder.appendingPathComponent("modules"))
    }

    static var pieTool: String? {
        ["/opt/homebrew/bin/pie", "/usr/local/bin/pie"].first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private func buildPIE(_ name: String, jobs: String) throws -> URL {
        guard let pie = Self.pieTool else { throw LocalError("未找到 PIE。请安装 PIE，或切换到 PECL。") }
        guard PIEIndex.valid(name) else { throw LocalError("PIE 包名无效。") }
        let tag = name + ":" + release.version
        report(.build, "PIE · " + tag + " · PHP " + target.version)
        // The PHP running PIE can be newer than the target PHP. PIE stages the
        // build in this job's private directory. The usual transaction installs it.
        let runner = ["/opt/homebrew/opt/php/bin/php", "/usr/local/opt/php/bin/php", target.php.path]
            .first { fm.isExecutableFile(atPath: $0) } ?? target.php.path
        try run(runner, [pie, "build", "--no-ansi", "--no-interaction", "--with-php-config=" + config.path,
                         "--with-phpize-path=" + phpize.path, "-j" + jobs, tag], timeout: 1800)
        let stage = root.appendingPathComponent("pie")
        var matches = [URL]()
        for folder in try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil) {
            let source = folder.appendingPathComponent("vendor/" + name).resolvingSymlinksInPath()
            guard source.path.hasPrefix(stage.resolvingSymlinksInPath().path + "/"),
                  let files = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey],
                                            options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in files where url.lastPathComponent.lowercased() == package.id + ".so" {
                let directory = url.deletingLastPathComponent()
                guard directory.lastPathComponent == "modules",
                      url.resolvingSymlinksInPath().path.hasPrefix(source.path + "/") else { continue }
                matches.append(try artifact(in: directory))
            }
        }
        guard matches.count == 1, let result = matches.first else {
            throw LocalError("PIE 未产生唯一的 " + package.id + ".so，请确认包名、版本及构建依赖。")
        }
        return result
    }

    private func artifact(in directory: URL) throws -> URL {
        let items = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        guard let file = items.first(where: { $0.lastPathComponent.lowercased() == package.id + ".so" }),
              file.resolvingSymlinksInPath().path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
              try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType == .typeRegular else {
            throw LocalError("未生成匹配的 \(package.id).so。此扩展可能需要额外的依赖或编译选项。")
        }
        return file
    }

    @discardableResult
    private func run(_ path: String, _ args: [String], in folder: URL? = nil, timeout: TimeInterval) throws -> String {
        try Task.checkCancellation()
        let log = root.appendingPathComponent(UUID().uuidString + ".log")
        guard fm.createFile(atPath: log.path, contents: nil) else { throw LocalError("无法在临时目录创建构建日志。") }
        let file = try FileHandle(forWritingTo: log)
        defer { try? file.close() }
        let process = Process()
        process.currentDirectoryURL = folder ?? root
        process.executableURL = URL(fileURLWithPath: path)
        process.environment = environment
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = file
        process.standardError = file
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        let limit = Date().addingTimeInterval(timeout)
        while finished.wait(timeout: .now() + .milliseconds(160)) == .timedOut {
            guard Task.isCancelled || Date() > limit else { continue }
            let pid = process.processIdentifier
            if process.isRunning && pid > 1 {
                let targetPID = getpgid(pid) == pid ? -pid : pid
                kill(targetPID, SIGTERM)
                if finished.wait(timeout: .now() + 2) == .timedOut && process.isRunning {
                    kill(targetPID, SIGKILL)
                    process.waitUntilExit()
                }
            }
            try Task.checkCancellation()
            throw LocalError("构建超时，已停止。")
        }
        try Task.checkCancellation()
        let data = try Data(contentsOf: log, options: .mappedIfSafe)
        if path == "/usr/bin/tar", args.first == "-tzf", data.count > 4_000_000 {
            throw LocalError("发布包中的文件清单过大，已停止解包。")
        }
        let text = String(decoding: data.suffix(4_000_000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if process.terminationStatus != 0 {
            let lines = text.split(separator: "\n")
            let issues = lines.filter { $0.localizedCaseInsensitiveContains("error:") || $0.contains("curl:") }
            let detail = (issues.isEmpty ? Array(lines.suffix(16)) : Array(issues.prefix(8)))
                .map { String($0.prefix(350)) }.joined(separator: "\n")
            let tool = URL(fileURLWithPath: path).lastPathComponent
            throw LocalError("\(tool) 执行失败（\(process.terminationStatus)）。\n" + String(detail.suffix(1900)))
        }
        return text
    }
}
