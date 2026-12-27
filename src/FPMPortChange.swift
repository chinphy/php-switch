import Foundation
import Darwin

extension FPMPortPlan {
    /// Validate the proposed value with the target version before changing any
    /// file. A running service is restarted only by the explicit save action.
    func apply(_ entry: FPMPortEntry, port: Int, start: Bool, manager: FPMManager) throws -> FPMStatus {
        guard manager.targets.contains(target), entries.contains(entry),
              let proposed = FPMEndpoint(entry.endpoint.address(port)), proposed.port != entry.endpoint.port else {
            throw LocalError("目标或端口号无效，请重新选择。")
        }
        func checkSource() throws {
            try entry.verifyIndependent(target, among: manager.targets)
            guard try FPMPortEntry.read(target).contains(entry) else {
                throw LocalError("配置已被其他程序修改，请刷新后重试。")
            }
        }
        try checkSource()
        let original = try FPMCheck(target: target)
        guard original.poolListeners[entry.pool] == entry.endpoint.address else {
            throw LocalError("进程池实际使用的监听地址已变化，请重新打开端口设置。")
        }
        var expectedPools = original.poolListeners
        expectedPools[entry.pool] = proposed.address
        let preview = try FPMCheck(target: target, preview: (entry.pool, proposed.address))
        guard preview.poolListeners == expectedPools, preview.pidFile == original.pidFile else {
            throw LocalError("无法确认新端口只影响所选进程池。")
        }
        guard preview.addresses.compactMap(FPMEndpoint.init).filter(proposed.overlaps).count == 1 else {
            throw LocalError("当前 PHP 的其他进程池或状态页也使用此地址，请选择其他端口。")
        }
        let states = manager.snapshot()
        guard let current = states[target.version], current.target == target, current.state == expected.state,
              current.pid == expected.pid, current.canEditPort else {
            throw LocalError("PHP-FPM 服务状态已变化，请刷新后重试。")
        }
        if let collision = states.first(where: { id, state in
            id != target.version && state.running && state.listeners.compactMap(FPMEndpoint.init).contains(where: proposed.overlaps)
        }) {
            throw LocalError("PHP \(collision.key) 的 FPM 正在使用 \(proposed.address)，请选择其他端口。")
        }
        if current.running || start {
            try preview.validate(previous: current, all: states)
        } else {
            try FPMCheck.checkTCP(proposed.address)
        }
        try checkSource()
        var issued = false
        var activated: FPMStatus?
        return try entry.install(port) {
            let actual = try FPMCheck(target: target)
            guard actual.poolListeners == expectedPools, actual.addresses.sorted() == preview.addresses.sorted(),
                  actual.pidFile == preview.pidFile else {
                throw LocalError("写入后的监听配置与预检结果不一致。")
            }
            guard current.running || start else {
                guard let saved = manager.snapshot()[target.version], saved.state == .stopped,
                      saved.listeners.contains(proposed.address) else {
                    throw LocalError("服务已变化或未读到新端口。")
                }
                return saved
            }
            let result = try manager.perform(current.running ? .restart : .start, expected: current) {
                issued = true
            }
            activated = result
            guard result.state == .running,
                  result.listeners.compactMap(FPMEndpoint.init).contains(where: { $0.port == port }) else {
                throw LocalError("服务没有监听新的端口 \(port)。")
            }
            return result
        } recover: {
            guard issued else { return }
            if current.running {
                guard let now = manager.snapshot()[target.version] else { throw LocalError("未找到原服务。") }
                if now.state == .running && now.listeners == current.listeners { return }
                guard now.allows(.restart) else { throw LocalError("请检查原服务状态。") }
                let restored = try manager.perform(.restart, expected: now)
                guard restored.listeners == current.listeners else { throw LocalError("未能确认原监听地址。") }
            } else if let activated {
                _ = try manager.perform(.stop, expected: activated)
            }
        }
    }
}

extension FPMPortEntry {
    /// Swap complete files on the same filesystem. Preserve the original file,
    /// including permissions and metadata, until both config and service verify.
    func install(_ port: Int, verify: () throws -> FPMStatus, recover: () throws -> Void) throws -> FPMStatus {
        let fm = FileManager.default
        let next = try changed(to: port)
        let old = Data(source.utf8)
        let backup = file.deletingLastPathComponent().appendingPathComponent(".php-switch-port-\(UUID().uuidString).tmp")
        try fm.copyItem(at: file, to: backup)
        var keepBackup = false
        defer { if !keepBackup { try? fm.removeItem(at: backup) } }

        func writeCopy() throws {
            let handle = try FileHandle(forWritingTo: backup)
            defer { try? handle.close() }
            try handle.truncate(atOffset: 0)
            try handle.write(contentsOf: next)
            try handle.synchronize()
        }
        func swap() throws {
            guard renamex_np(file.path, backup.path, UInt32(RENAME_SWAP)) == 0 else {
                throw LocalError("无法替换 \(file.path)。" + String(cString: strerror(errno)))
            }
        }
        func matches(_ url: URL, _ bytes: Data, _ number: UInt64) -> Bool {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_dev == device, info.st_ino == number,
                  info.st_nlink == 1, (info.st_mode & S_IFMT) == S_IFREG, info.st_size == bytes.count else { return false }
            return (try? Data(contentsOf: url)) == bytes
        }
        try writeCopy()
        var copied = stat()
        guard lstat(backup.path, &copied) == 0, matches(backup, next, copied.st_ino), matches(file, old, inode) else {
            throw LocalError("检测到外部修改，为保留你的更改已停止写入。")
        }
        try swap()
        do {
            guard matches(backup, old, inode) else { throw LocalError("写入期间原配置已变化。") }
            let result = try verify()
            guard matches(file, next, copied.st_ino), matches(backup, old, inode) else {
                throw LocalError("验证期间文件已被其他程序修改。")
            }
            return result
        } catch {
            let problem = error.localizedDescription
            do {
                guard matches(file, next, copied.st_ino) else {
                    throw LocalError("检测到外部修改，已保留新内容。")
                }
                try swap()
            } catch {
                keepBackup = true
                throw LocalError("\(problem)\n自动恢复未完成。\(error.localizedDescription)\n原文件保留在 \(backup.path)。")
            }
            do { try recover() }
            catch { throw LocalError("原端口配置已还原，请检查服务状态。\(error.localizedDescription)\n\(problem)") }
            throw LocalError("端口修改未完成，原配置已还原。\n" + problem)
        }
    }
}
