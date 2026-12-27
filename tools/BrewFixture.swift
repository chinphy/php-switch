import Foundation

/// This harness never runs the user's brew for a write. Test recipes install a
/// tiny CLI stand-in from a local archive and have no network dependencies.
struct BrewFixture {
    let root: URL
    let brew: Homebrew
    let local: LocalPHP

    init() throws {
        let env = ProcessInfo.processInfo.environment
        root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        local = LocalPHP(home: root.appendingPathComponent("home"))
        brew = Homebrew(prefix: root.appendingPathComponent("brew"))
        guard root.lastPathComponent == "isolated",
              root.deletingLastPathComponent().lastPathComponent.hasPrefix(".compile.homebrew."),
              env["HOME"] == local.home.path, env["XDG_CONFIG_HOME"] == local.home.path + "/.config",
              env["HOMEBREW_NO_INSTALL_FROM_API"] == "1",
              brew.executable.resolvingSymlinksInPath().path == brew.executable.path,
              try brew.run(["--cellar"]) == brew.cellar.path else { throw LocalError("Private prefix required") }
        try brew.verify()
        let script = #"""
        typeset -gA _PHP_SWITCH_SEEN
        for d in "$HOME:h"/brew/opt/php*/bin(N); do
          version="$("$d/php" -v)"
          version="${${version#PHP }%% *}"
          [[ -n "${_PHP_SWITCH_SEEN[$version]}" ]] || _PHP_SWITCH_SEEN[$version]="$d"
        done
        php-switch() {
          (( ${#_PHP_SWITCH_SEEN} > 0 )) || return 1
          if [[ "$1" == reset ]]; then
            command unlink "$HOME/.php-switch/default"
          else
            [[ -n "${_PHP_SWITCH_SEEN[$1]}" ]] || return 1
            print -r -- "$1" >| "$HOME/.php-switch/default"
          fi
        }
        """#
        try script.write(to: local.script, atomically: true, encoding: .utf8)
    }

    func recipe(_ key: BrewFormula, _ version: String) throws {
        let fm = FileManager.default
        let source = root.appendingPathComponent("fixture-" + version)
        let archive = source.appendingPathExtension("tar.gz")
        let branch = BrewFormula.branch(of: version)
        let config = brew.prefix.appendingPathComponent("etc/php/" + branch)
        let data: [String: Any] = ["php": version, "modules": ["Core": version, "json": version], "scanned": "",
                                   "scanPath": "", "ini": config.path + "/php.ini", "directory": config.path + "/modules"]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: data, options: .withoutEscapingSlashes), as: UTF8.self)
        let fake = """
        #!/bin/sh
        case "$1" in
            -v) echo 'PHP \(version) (cli)' ;;
            -n) printf 'Core\\njson' ;;
            *) echo '\(json)' ;;
        esac
        """
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        let php = source.appendingPathComponent("php")
        try fake.write(to: php, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: php.path)
        _ = try local.execute("/usr/bin/tar", ["-czf", archive.path, "-C", root.path, source.lastPathComponent],
                              environment: ["COPYFILE_DISABLE": "1"])
        let hash = try local.execute("/usr/bin/shasum", ["-a", "256", archive.path]).prefix(64)
        let name = key.branch.map { "PhpAT" + $0.replacingOccurrences(of: ".", with: "") } ?? "Php"
        let content = """
        class \(name) < Formula
          desc "PHP Switch isolated fixture"
          homepage "https://example.invalid/"
          url "\(archive.absoluteString)"
          version "\(version)"
          sha256 "\(hash)"
          license "MIT"
          \(key.branch == nil ? "" : "keg_only :versioned_formula")

          def install
            bin.install "php"
            (etc/"php/\(branch)/modules").mkpath
            file = etc/"php/\(branch)/php.ini"
            file.write("; fixture") unless file.exist?
          end
        end
        """
        let tap = key.source == .core ? "homebrew/homebrew-core" : "shivammathur/homebrew-php"
        let formula = brew.prefix.appendingPathComponent("Library/Taps/\(tap)/Formula/\(key.name).rb")
        try content.write(to: formula, atomically: true, encoding: .utf8)
    }
}
