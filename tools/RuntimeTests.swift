import Foundation

/// Runs against a private home and simulated Homebrew/MAMP trees. No installed
/// PHP, shell configuration or network access is required.
@main
struct RuntimeTests {
    static func main() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("PHP Switch's test $HOME " + UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: home) }
        let opt = home.appendingPathComponent("brew/opt")
        let intel = home.appendingPathComponent("usr/local/opt")
        let mamp = home.appendingPathComponent("MAMP/bin/php")
        let local = LocalPHP(home: home, roots: [opt, intel, mamp])
        let settings = home.appendingPathComponent(".php-switch")
        let saved = settings.appendingPathComponent("default")

        func check(_ name: String, _ success: Bool) throws {
            guard success else { throw LocalError("Failed: " + name) }
            print("OK", name)
        }
        func reject(_ name: String, _ action: () throws -> Void) throws {
            do { try action() } catch { print("OK", name); return }
            throw LocalError("Expected failure: " + name)
        }
        func install(_ prefix: URL, _ version: String) throws {
            let bin = prefix.appendingPathComponent("bin")
            try fm.createDirectory(at: bin, withIntermediateDirectories: true)
            let php = bin.appendingPathComponent("php")
            let stub = #"""
            #!/bin/sh
            case "$1" in
              -n) if [ "$3" = 'echo PHP_VERSION;' ]; then echo '\#(version)'; else echo Core; fi ;;
              -d) echo '{"php":"\#(version)","ini":"","directory":"modules","scanned":"","scanPath":"","modules":{"Core":"\#(version)","swoole":"5.0.3"}}' ;;
              *) exit 1 ;;
            esac
            """#
            try stub.write(to: php, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: php.path)
        }

        try check("First launch with no PHP", try local.scan(allowEmpty: true).versions.isEmpty)
        try local.changeDefault(nil)
        try check("Reading and resetting an empty home create no files", !fm.fileExists(atPath: settings.path))
        try reject("No PHP for a required scan") { _ = try local.scan() }
        let keg = home.appendingPathComponent("brew/Cellar/php@8.2/8.2.31")
        try install(keg, "8.2.31")
        try fm.createDirectory(at: keg.appendingPathComponent("sbin"), withIntermediateDirectories: false)
        try fm.createDirectory(at: opt, withIntermediateDirectories: true)
        for name in ["php", "php@8.2", "php@8.4"] {
            try fm.createSymbolicLink(at: opt.appendingPathComponent(name), withDestinationURL: keg)
        }
        try install(intel.appendingPathComponent("php"), "8.2.31")
        try install(intel.appendingPathComponent("php@8.9"), "8.9.12")
        try install(mamp.appendingPathComponent("php8.10.1"), "8.10.1")
        try install(opt.appendingPathComponent("other"), "9.9.9")
        try fm.createSymbolicLink(at: opt.appendingPathComponent("php@8.0"), withDestinationURL: home.appendingPathComponent("missing"))

        let data = try local.scan()
        try check("Numeric order and unique real versions", data.versions.map(\.id) == ["8.10.1", "8.9.12", "8.2.31"])
        let php = opt.appendingPathComponent("php@8.2/bin/php")
        try check("Canonical Homebrew path wins over aliases and duplicates", data.version("8.2.31")?.php.path == php.path)
        try check("Swoole metadata", data.version("8.2.31")?.swoole == "5.0.3")
        try check("No changes while browsing", data.selected == nil && !fm.fileExists(atPath: settings.path))
        try local.changeDefault("8.2.31")
        try check("New default compatible with the existing format", try String(contentsOf: saved, encoding: .utf8) == "8.2.31\n")
        try check("Native default resolution", try local.binary(for: "8.2.31").path == php.path)
        let bin = php.deletingLastPathComponent()
        try check("Both bin and sbin", LocalPHP.pathPrefix(for: php) == bin.path + ":" + opt.appendingPathComponent("php@8.2/sbin").path)
        let mampBinary = try local.binary(for: "8.10.1")
        try check("No nonexistent sbin for MAMP", LocalPHP.pathPrefix(for: mampBinary) == mampBinary.deletingLastPathComponent().path)
        let command = data.version("8.2.31")!.command
        let path = try local.execute("/bin/zsh", ["-f", "-c", command + "\nwhence -p php"])
        try check("Current shell command handles quotes, spaces and dollar signs", path == php.path)
        for invalid in ["8.2", "8.2.31\n", "8.2.31;id", "9.9.9"] {
            try reject("Invalid or unavailable version " + invalid.debugDescription) { try local.changeDefault(invalid) }
        }
        try check("No changes on errors", local.defaultVersion == "8.2.31")
        try "8.9.12\n".write(to: saved, atomically: true, encoding: .utf8)
        try check("External default changes picked up on refresh", try local.scan().selected == "8.9.12")
        try fm.removeItem(at: intel.appendingPathComponent("php@8.9"))
        try check("Missing saved default reported", try local.scan().warnings.contains { $0.contains("8.9.12") })
        try local.changeDefault("8.10.1")
        try check("Changed default", try local.scan().selected == "8.10.1")
        try local.changeDefault(nil)
        try local.changeDefault(nil)
        try check("Idempotent reset", !fm.fileExists(atPath: saved.path))
        let other = home.appendingPathComponent("other")
        try "untouched".write(to: other, atomically: false, encoding: .utf8)
        try fm.createSymbolicLink(at: saved, withDestinationURL: other)
        try reject("Protect symlinks on save") { try local.changeDefault("8.2.31") }
        try reject("Protect symlinks on reset") { try local.changeDefault(nil) }
        try check("Link target preserved", try String(contentsOf: other, encoding: .utf8) == "untouched")
        try fm.removeItem(at: saved)
        try fm.createDirectory(at: saved, withIntermediateDirectories: false)
        try reject("Never remove a directory on reset") { try local.changeDefault(nil) }

        let bad = opt.appendingPathComponent("php@broken")
        try install(bad, "invalid")
        let partial = try local.scan(allowEmpty: true)
        try check("Broken PHP leaves good versions visible and disables unsafe changes",
                  partial.incomplete && partial.versions.count == 2 && partial.warnings.first?.contains("php@broken") == true)
        let broken = home.appendingPathComponent("broken")
        try install(broken.appendingPathComponent("php"), "invalid")
        try reject("A failed probe never looks like a first launch") {
            _ = try LocalPHP(home: home, roots: [broken]).scan(allowEmpty: true)
        }
    }
}
