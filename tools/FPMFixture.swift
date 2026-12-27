import Foundation
import Darwin

/// Real PHP-FPM, but with no php.ini, a private pool, logs, socket, PID file
/// and launchd label. No php-switch script or production service file is used.
struct FPMFixture {
    let target: FPMTarget
    let pool: URL
    let socketPath: String
    let root: URL

    init(_ runtime: Runtime, listen: String, quiet: Bool = false) throws {
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        guard base.lastPathComponent.hasPrefix(".compile.fpm."),
              let real = FPMTarget.discover(runtime, brew: .system, home: LocalPHP().home) else {
            throw LocalError("Tests need an installed PHP-FPM binary and private scratch directory.")
        }
        let dir = base.appendingPathComponent(runtime.id)
        root = dir
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("pools"), withIntermediateDirectories: true)
        let config = dir.appendingPathComponent("php-fpm.conf")
        let file = dir.appendingPathComponent("fpm.plist")
        let label = "local.chinphy.PHPSwitch.test." + UUID().uuidString
        target = FPMTarget(version: runtime.id, executable: real.executable, config: config, label: label, serviceFile: file)
        socketPath = dir.appendingPathComponent("fpm.sock").path
        pool = dir.appendingPathComponent("pools/www.conf")
        let global = """
        [global]
        daemonize = no
        log_level = \(quiet ? "warning" : "notice")
        error_log = \(dir.path)/error.log
        pid = \(dir.path)/fpm.pid
        include = \(dir.path)/pools/*.conf

        """
        try global.write(to: config, atomically: true, encoding: .utf8)
        try setListen(listen)
        let job: [String: Any] = [
            "Label": label, "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 1,
            "ProgramArguments": [real.executable.path, "--nodaemonize", "-n", "-y", config.path],
            "WorkingDirectory": dir.path, "StandardErrorPath": dir.appendingPathComponent("stderr.log").path
        ]
        try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(to: file)
    }

    func setListen(_ address: String, extra: String = "") throws {
        let text = """
        [www]
        listen = \(address)
        listen.allowed_clients = 127.0.0.1
        pm = dynamic
        pm.max_children = 5
        pm.start_servers = 2
        pm.min_spare_servers = 1
        pm.max_spare_servers = 3
        \(extra)

        """
        try text.write(to: pool, atomically: true, encoding: .utf8)
    }

    static func tcpAddress() throws -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw LocalError("No test socket") }
        defer { close(fd) }
        var local = sockaddr_in()
        local.sin_family = sa_family_t(AF_INET)
        local.sin_addr.s_addr = inet_addr("127.0.0.1")
        local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        var size = socklen_t(local.sin_len)
        let ok = withUnsafeMutablePointer(to: &local) { address in
            address.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0 }
        }
        guard ok else { throw LocalError("Could not find a free local test port") }
        return "127.0.0.1:" + String(UInt16(bigEndian: local.sin_port))
    }
}
