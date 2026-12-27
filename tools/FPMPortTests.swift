import AppKit
import Darwin
import SwiftUI

extension FPMTests {
    static func verifyPortFiles(_ a: FPMFixture, _ b: FPMFixture, manager: FPMManager) throws {
        let fm = FileManager.default
        let first = a.target.version
        let second = b.target.version
        let common = try FPMFixture.tcpAddress()
        try a.setListen(common)
        try b.setListen(common)
        let before = try Data(contentsOf: a.pool)
        try check("Strict decimal ports", ["0", "65536", "-3", "2048x", "1.2", " 80", "1\n2", "１２", ""]
            .allSatisfy { FPMEndpoint.number($0) == nil } && FPMEndpoint.number("1") == 1 && FPMEndpoint.number("65535") == 65535)
        try check("Host retained", ["9000", "[::1]:9000", "localhost:9000", "127.0.0.1:9000", "*:9000"].allSatisfy {
            FPMEndpoint($0)?.address(9001) == $0.replacingOccurrences(of: "9000", with: "9001")
        })
        let original = try FPMPortPlan(manager.snapshot()[second]!, manager: manager)
        let entry = original.entries[0]
        let free = original.suggestion(for: entry)!
        try check("Both stopped and duplicate config detected", original.otherVersion(using: entry.endpoint) == first &&
                  free != entry.endpoint.port)
        try rejected("Reject same port", containing: "无效") {
            _ = try original.apply(entry, port: entry.endpoint.port, start: false, manager: manager)
        }
        try rejected("Invalid port never written", containing: "无效") {
            _ = try original.apply(entry, port: 70000, start: false, manager: manager)
        }
        let lockFD = socket(AF_INET, SOCK_STREAM, 0)
        guard lockFD >= 0 else { throw LocalError("Unable to reserve local test port.") }
        defer { close(lockFD) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_port = UInt16(free).bigEndian
        let size = socklen_t(addr.sin_len)
        let held = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(lockFD, $0, size) == 0 && listen(lockFD, 1) == 0 }
        }
        try check("Hold suggested port after loading", held)
        try rejected("Other process owns this port", containing: "占用") {
            _ = try original.apply(entry, port: free, start: false, manager: manager)
        }
        try check("Rejected port leaves config unchanged", try Data(contentsOf: b.pool) == Data(entry.source.utf8))
        let fallback = original.suggestion(for: entry)!
        try check("Alternative suggestion skips occupied port", fallback != free)
        var recovered = false
        try rejected("Rollback after verification failure", containing: "已还原") {
            _ = try entry.install(fallback) { throw LocalError("test failure") } recover: { recovered = true }
        }
        try check("Rollback restores bytes and identity", try recovered && FPMPortEntry.read(b.target)[0] == entry)

        let shared = a.root.appendingPathComponent("shared.conf")
        try "[global]\ninclude = \(b.pool.path)\n".write(to: shared, atomically: true, encoding: .utf8)
        let sharing = FPMTarget(version: first, executable: a.target.executable, config: shared,
                                label: a.target.label, serviceFile: a.target.serviceFile)
        try rejected("Shared pool protected", containing: "也使用") {
            try entry.verifyIndependent(b.target, among: [sharing, b.target])
        }
        try b.setListen(common, extra: "; an external edit")
        try rejected("Concurrent edit protected", containing: "变化") {
            _ = try original.apply(entry, port: fallback, start: false, manager: manager)
        }
        try check("External edit preserved", try String(contentsOf: b.pool, encoding: .utf8).contains("; an external edit"))
        try b.setListen(b.socketPath)
        try rejected("Socket has no numeric port", containing: "Unix Socket") { _ = try FPMPortEntry.read(b.target) }
        try b.setListen(common, extra: "listen = \(common)")
        try rejected("Ambiguous pool skipped", containing: "多条") { _ = try FPMPortEntry.read(b.target) }
        let extra = try FPMFixture.tcpAddress()
        let source = """
        ; 测试：保留注释和行尾
        [www]
        ;listen = 127.0.0.1:1
        listen = \(common)
        pm = ondemand
        pm.max_children = 2
        [worker]
          listen  =  "\(extra)"  ; retain this comment
        listen.allowed_clients = 127.0.0.1
        pm = ondemand
        pm.max_children = 2

        """.replacingOccurrences(of: "\n", with: "\r\n")
        try source.write(to: b.pool, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o640], ofItemAtPath: b.pool.path)
        let multi = try FPMPortPlan(manager.snapshot()[second]!, manager: manager)
        try check("Multiple named pools", multi.entries.map(\.pool) == ["www", "worker"])
        let worker = multi.entries[1]
        let replacement = multi.suggestion(for: worker)!
        let saved = try multi.apply(worker, port: replacement, start: false, manager: manager)
        let expected = source.replacingOccurrences(of: extra, with: worker.endpoint.address(replacement))
        let mode = (try fm.attributesOfItem(atPath: b.pool.path)[.posixPermissions] as? NSNumber)?.intValue
        try check("Save only one pool, unchanged comments, quotes, CRLF and mode",
                  try saved.state == .stopped && Data(contentsOf: b.pool) == Data(expected.utf8) && mode == 0o640)
        try check("Other version untouched", try Data(contentsOf: a.pool) == before)
        try check("No transaction files left", try fm.contentsOfDirectory(atPath: b.pool.deletingLastPathComponent().path) == ["www.conf"])
        try b.setListen(common)
    }
}
