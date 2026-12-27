import Foundation
import Darwin

enum FPMCommand {
    struct Output {
        let status: Int32
        let text: String
    }

    static func run(_ executable: String, _ args: [String], timeout: TimeInterval = 12) throws -> Output {
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = args
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = pipe
        task.standardError = pipe
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["LC_ALL"] = "C"
        task.environment = env
        try task.run()
        let limit = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: limit)
        defer { limit.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationReason == .exit else { throw LocalError("PHP-FPM 检查超时或被中断，请刷新状态。") }
        return Output(status: task.terminationStatus, text: String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @discardableResult static func launch(_ args: [String]) throws -> String {
        let result = try run("/bin/launchctl", args, timeout: 35)
        guard result.status == 0 else {
            throw LocalError("launchctl 执行失败（\(result.status)）。\n" + String(result.text.prefix(420)))
        }
        return result.text
    }

    /// Query the GUI domain in one pass, regardless of the number of versions.
    struct Job {
        let pid: Int32?
        let code: String
    }
    static func jobs(labels: Set<String>) throws -> [String: Job] {
        guard !labels.isEmpty else { return [:] }
        let table = try launch(["list"])
        var result = [String: Job]()
        for line in table.split(whereSeparator: \.isNewline) {
            let fields = line.split(maxSplits: 2, whereSeparator: \.isWhitespace)
            guard fields.count == 3, labels.contains(String(fields[2])) else { continue }
            result[String(fields[2])] = Job(pid: Int32(fields[0]), code: String(fields[1]))
        }
        return result
    }

    static func loadedProgram(_ service: String) throws -> String? {
        let response = try run("/bin/launchctl", ["print", service])
        if response.status == 113 || response.text.contains("Could not find service") { return nil }
        let key = "program = "
        guard response.status == 0, let line = response.text.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { $0.hasPrefix(key) }) else {
            throw LocalError("无法核对 launchd 服务 \(service) 的可执行文件。")
        }
        return String(line.dropFirst(key.count))
    }
}

/// The process name alone cannot distinguish versions or workers from masters.
/// libproc provides the executable and listening sockets of this exact process.
struct FPMProcess {
    let pid: Int32
    let uid: uid_t
    let executable: String
    let started: UInt64

    init?(_ pid: Int32) {
        var path = [CChar](repeating: 0, count: 4096)
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard pid > 1, proc_pidpath(pid, &path, UInt32(path.count)) > 0,
              proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        self.pid = pid
        uid = info.pbi_uid
        executable = String(cString: path)
        started = UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
    }

    static func masters() throws -> [FPMProcess] {
        let result = try FPMCommand.run("/usr/bin/pgrep", ["-f", "^php-fpm: master process "])
        if result.status == 1 { return [] }
        guard result.status == 0 else { throw LocalError("无法检查 PHP-FPM 进程。") }
        return result.text.split(whereSeparator: \.isNewline).compactMap { Int32($0).flatMap(FPMProcess.init) }
    }

    func listeners() -> [String] {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        let stride = MemoryLayout<proc_fdinfo>.stride
        guard needed > 0 else { return [] }
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: min(16384, Int(needed) / stride + 16))
        let size = descriptors.withUnsafeMutableBytes { bytes in
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, bytes.baseAddress, Int32(bytes.count))
        }
        guard size > 0 else { return [] }
        var addresses = Set<String>()
        let length = Int32(MemoryLayout<socket_fdinfo>.stride)
        for descriptor in descriptors.prefix(Int(size) / stride) where descriptor.proc_fdtype == PROX_FDTYPE_SOCKET {
            var info = socket_fdinfo()
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, length) == length else { continue }
            let socket = info.psi
            if socket.soi_kind == SOCKINFO_TCP, socket.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN {
                var addr = socket.soi_proto.pri_tcp.tcpsi_ini
                let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: addr.insi_lport))
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                let len = socklen_t(buffer.count)
                if socket.soi_family == AF_INET,
                   inet_ntop(AF_INET, &addr.insi_laddr.ina_46.i46a_addr4, &buffer, len) != nil {
                    addresses.insert(String(cString: buffer) + ":\(port)")
                } else if socket.soi_family == AF_INET6, inet_ntop(AF_INET6, &addr.insi_laddr.ina_6, &buffer, len) != nil {
                    addresses.insert("[" + String(cString: buffer) + "]:\(port)")
                }
            } else if socket.soi_kind == SOCKINFO_UN, Int32(socket.soi_options) & SO_ACCEPTCONN != 0 {
                var path = socket.soi_proto.pri_un.unsi_addr.ua_sun.sun_path
                let value = withUnsafeBytes(of: &path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                if !value.isEmpty { addresses.insert(value) }
            }
        }
        return addresses.sorted()
    }
}
