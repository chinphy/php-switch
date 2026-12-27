import Foundation
import Darwin

struct FPMManager {
    let targets: [FPMTarget]

    func snapshot() -> [String: FPMStatus] {
        guard !targets.isEmpty else { return [:] }
        var entries = [String: FPMStatus]()
        do {
            let jobs = try FPMCommand.jobs(labels: Set(targets.map(\.label)))
            let masters = try FPMProcess.masters()
            for target in targets {
                do {
                    entries[target.version] = try status(target, job: jobs[target.label], masters: masters)
                } catch {
                    entries[target.version] = FPMStatus(state: .unknown, target: target, detail: error.localizedDescription)
                }
            }
        } catch {
            for target in targets {
                entries[target.version] = FPMStatus(state: .unknown, target: target, detail: error.localizedDescription)
            }
        }
        return entries
    }

    private func status(_ target: FPMTarget, job: FPMCommand.Job?, masters: [FPMProcess]) throws -> FPMStatus {
        let fm = FileManager.default
        if let job {
            if let pid = job.pid, let process = FPMProcess(pid) {
                guard process.uid == getuid(), target.owns(process.executable) else {
                    throw LocalError("服务标签已由其他安装或用户占用，无法操作。")
                }
                let endpoints = process.listeners()
                return FPMStatus(state: endpoints.isEmpty ? .waiting : .running, target: target,
                                 pid: pid, listeners: endpoints)
            }
            guard let program = try FPMCommand.loadedProgram(target.service), target.owns(program) else {
                throw LocalError("服务目标已更改，请刷新状态。")
            }
            return FPMStatus(state: .failed, target: target, listeners: target.configuration().addresses,
                             detail: "launchd 仍有此项，但未检测到运行中的主进程。上次退出状态为 \(job.code)。")
        }
        if let other = masters.first(where: { target.owns($0.executable) }) {
            return FPMStatus(state: .external, target: target, pid: other.pid, listeners: other.listeners(),
                             detail: "该进程由外部工具或其他用户启动，请通过原启动方式管理。")
        }
        if fm.fileExists(atPath: "/Library/LaunchDaemons/" + target.label + ".plist"),
           let system = try FPMCommand.loadedProgram("system/" + target.label), target.owns(system) {
            return FPMStatus(state: .unknown, target: target, detail: "此版本由系统级服务管理，请在原服务中查看或操作。")
        }
        guard fm.isReadableFile(atPath: target.config.path) else {
            return FPMStatus(state: .unavailable, target: target, detail: "无法读取 " + target.config.path)
        }
        return FPMStatus(state: .stopped, target: target, listeners: target.configuration().addresses)
    }

    /// A service command is only addressed to the current GUI domain. No process
    /// is killed by name, no automatic login setting is changed, and no external
    /// or root-owned daemon is ever adopted.
    func perform(_ action: FPMAction, expected: FPMStatus, onIssued: () -> Void = {}) throws -> FPMStatus {
        guard let target = expected.target, targets.contains(target), expected.allows(action) else {
            throw LocalError("PHP-FPM 目标已变化，请重新检测。")
        }
        let state = snapshot()
        guard let before = state[target.version], before.allows(action), before.pid == expected.pid,
              before.state == expected.state else {
            throw LocalError("PHP \(target.version) 的 FPM 状态已变化，已停止本次操作。")
        }
        if action != .stop {
            let check = try FPMCheck(target: target)
            try check.validate(previous: before, all: state)
        }
        let previous = before.pid.flatMap(FPMProcess.init)
        switch action {
        case .start:
            guard try FPMCommand.loadedProgram(target.service) == nil,
                  try FPMCommand.loadedProgram("system/" + target.label) == nil else {
                throw LocalError("此服务已在 launchd 注册，请刷新状态并确认服务归属。")
            }
            try target.bootstrap()
        case .stop, .restart:
            guard let program = try FPMCommand.loadedProgram(target.service), target.owns(program),
                  let job = try FPMCommand.jobs(labels: [target.label])[target.label], job.pid == before.pid else {
                throw LocalError("当前服务与所选 PHP 不匹配，未执行操作。")
            }
            if let pid = job.pid {
                guard let process = FPMProcess(pid), process.uid == getuid(), target.owns(process.executable),
                      previous?.started == process.started else {
                    throw LocalError("PHP-FPM 主进程已改变，请刷新状态。")
                }
            }
            if action == .stop { try FPMCommand.launch(["bootout", target.service]) }
            else { try FPMCommand.launch(["kickstart", "-k", target.service]) }
        }

        // A port edit may need to restore the old listener after a failed
        // restart. A stale request rejected before launchd needs no recovery.
        onIssued()
        do {
            return try waitForTransition(action, target: target, previous: previous)
        } catch {
            // Prevent KeepAlive from retrying a new service that failed to bind.
            // Never unload an unrelated job or roll back an existing registration.
            if action == .start, let program = try? FPMCommand.loadedProgram(target.service),
               target.owns(program), let job = try? FPMCommand.jobs(labels: [target.label])[target.label],
               job.pid.flatMap(FPMProcess.init)?.listeners().isEmpty != false {
                _ = try? FPMCommand.launch(["bootout", target.service])
            }
            throw error
        }
    }

    private func waitForTransition(_ action: FPMAction, target: FPMTarget, previous: FPMProcess?) throws -> FPMStatus {
        let deadline = ProcessInfo.processInfo.systemUptime + 24
        var ready: Int32?
        repeat {
            let job = try FPMCommand.jobs(labels: [target.label])[target.label]
            if action == .stop {
                let alive = previous.map { FPMProcess($0.pid)?.started == $0.started } ?? false
                if job == nil && !alive {
                    return FPMStatus(state: .stopped, target: target, listeners: target.configuration().addresses)
                }
            } else if let pid = job?.pid, let process = FPMProcess(pid), process.uid == getuid(),
                      target.owns(process.executable), process.started != previous?.started {
                let listening = process.listeners()
                if !listening.isEmpty && ready == pid {
                    return FPMStatus(state: .running, target: target, pid: pid, listeners: listening)
                }
                ready = listening.isEmpty ? nil : pid
            } else if let job, job.pid == nil, job.code != "0", job.code != "-" {
                throw LocalError("PHP-FPM 已退出（状态 \(job.code)）。请检查进程池设置、监听地址和错误日志。")
            }
            Thread.sleep(forTimeInterval: 0.18)
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw LocalError("等待 PHP-FPM \(action.rawValue)超时，尚未确认服务状态。请刷新并检查配置。")
    }
}
