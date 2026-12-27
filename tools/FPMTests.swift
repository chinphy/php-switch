import SwiftUI
import AppKit

@main @MainActor
struct FPMTests {
    static func check(_ name: String, _ ok: Bool) throws {
        guard ok else { throw LocalError("FAILED " + name) }
        print("OK", name)
        fflush(stdout)
    }

    static func rejected(_ name: String, containing text: String, _ operation: () throws -> Void) throws {
        do { try operation() }
        catch {
            try check(name + " (" + error.localizedDescription.prefix(60) + ")", error.localizedDescription.contains(text))
            return
        }
        throw LocalError("Unexpected success: " + name)
    }

    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let live = try LocalPHP().scan()
        guard let first = live.versions.first(where: { $0.id.hasPrefix("8.2.") }),
              let second = live.versions.first(where: { $0.id.hasPrefix("8.5.") }) else {
            throw LocalError("Tests need PHP 8.2 and 8.5.")
        }
        let address = try FPMFixture.tcpAddress()
        let a = try FPMFixture(first, listen: address)
        let b = try FPMFixture(second, listen: address, quiet: true)
        let targets = [a.target, b.target]
        let manager = FPMManager(targets: targets)
        let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let labels = targets.map { $0.label + "\n" }.joined()
        try labels.write(to: base.appendingPathComponent("labels"), atomically: true, encoding: .utf8)
        let inventory = Inventory(versions: [second, first], selected: first.id)
        let resolve: @Sendable (Runtime) -> FPMTarget? = { runtime in targets.first { $0.version == runtime.id } }
        let local = LocalPHP(home: base)
        let model = Model(backend: local, fpmResolver: resolve)
        model.data = inventory
        let size = NSSize(width: 930, height: 708)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        let view = NSHostingView(rootView: Dashboard(model: model))
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        window.setContentSize(size)
        window.setFrameOrigin(.init(x: -4350, y: -4200))
        window.orderBack(nil)

        Task { @MainActor in
            @MainActor func pause(_ ms: Int = 320) async {
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            }
            @MainActor func settle(_ active: Model) async throws {
                await pause()
                for _ in 0..<550 where active.busy || active.fpmStates.count != 2 { await pause(80) }
                if let error = active.fpmError { throw LocalError(error) }
                guard !active.busy, !Model.fpmExecuting else { throw LocalError("Service task did not complete.") }
                await pause(220)
            }
            @MainActor func click(_ x: CGFloat, _ y: CGFloat, in sheet: NSWindow? = nil) async throws {
                let surface = sheet ?? window
                let pt = NSPoint(x: x, y: surface.contentView!.bounds.height - y)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: surface.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    app.postEvent(event, atStart: false)
                }
                try await settle(model)
            }
            @MainActor func enterPort(_ text: String, in sheet: NSWindow) async throws {
                try await click(207, 168, in: sheet)
                guard let editor = sheet.firstResponder as? NSTextView else { throw LocalError("No port field") }
                editor.selectAll(nil)
                editor.insertText(text, replacementRange: editor.selectedRange())
                await pause()
            }
            @MainActor func openPorts() async throws -> (FPMPortSession, NSWindow) {
                try await click(673, 118)
                for _ in 0..<50 where model.portSession?.suggested == nil { await pause(80) }
                guard let session = model.portSession, let sheet = window.attachedSheet, session.suggested != nil else {
                    throw LocalError("No port editor: " + (model.portSession?.problem ?? "missing"))
                }
                return (session, sheet)
            }
            @MainActor func screenshot(_ name: String, _ pane: NSView? = nil) throws {
                guard let dir = ProcessInfo.processInfo.environment["PHP_SWITCH_TEST_SCREEN_DIR"] else { return }
                let view = pane ?? view
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: bitmap)
                let url = URL(fileURLWithPath: dir).appendingPathComponent(name + ".png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: url)
            }
            do {
                try await settle(model)
                let offA = model.fpmStatus(first), offB = model.fpmStatus(second)
                try check("Private labels inactive", offA.state == .stopped && offB.state == .stopped)
                try check("Parsed pool and listen directives", offA.listeners == [address] && a.target.configuration().pools == [a.pool])
                try check("Cannot stop inactive service", offA.allows(.start) && !offA.allows(.stop) && !offA.allows(.restart))
                try check("Can inspect a quiet configuration", try FPMCheck(target: b.target).addresses == [address])
                let marker = b.root.appendingPathComponent("occupied.sock")
                try "keep".write(to: marker, atomically: true, encoding: .utf8)
                try b.setListen(marker.path)
                try rejected("Existing socket path protected", containing: "路径已存在") {
                    _ = try manager.perform(.start, expected: offB)
                }
                try check("Existing path preserved", try String(contentsOf: marker, encoding: .utf8) == "keep")
                try b.setListen(address)
                let mismatch = FPMTarget(version: second.id, executable: b.target.executable, config: a.target.config,
                                         label: a.target.label, serviceFile: a.target.serviceFile)
                try rejected("Wrong executable", containing: "不匹配") { _ = try mismatch.launchArguments() }
                try await click(741, 118)
                let running = model.fpmStatus(first)
                try check("Start via button + TCP readiness", running.state == .running && running.pid != nil &&
                          running.listeners == [address] && !running.allows(.start) && running.allows(.stop) && running.allows(.restart))
                try check("Other version unchanged", model.fpmStatus(second).state == .stopped)
                model.notice = ""
                await pause()
                try screenshot("running")
                window.setContentSize(.init(width: 822, height: 540))
                window.appearance = NSAppearance(named: .darkAqua)
                await pause(500)
                try screenshot("running-small")
                window.setContentSize(size)
                window.appearance = NSAppearance(named: .aqua)
                await pause()
                let external = FPMTarget(version: first.id, executable: a.target.executable, config: a.target.config,
                                         label: a.target.label + ".other", serviceFile: nil)
                let readOnly = FPMManager(targets: [external]).snapshot()[first.id]!
                try check("External master is read-only", readOnly.state == .external && readOnly.pid == running.pid &&
                          !FPMAction.allCases.contains(where: readOnly.allows))
                try check("Label for a different installation is protected",
                          FPMManager(targets: [mismatch]).snapshot()[second.id]?.state == .unknown)
                try rejected("Concurrent start blocked", containing: first.id) {
                    _ = try manager.perform(.start, expected: offB)
                }
                try await click(108, 131)
                try screenshot("conflict")
                do { try await click(741, 118) }
                catch { if model.fpmError == nil { throw error } }
                await pause()
                try check("Conflict alert names the running version", model.fpmError?.contains(first.id) == true &&
                          model.fpmError?.contains(second.id) == true && window.attachedSheet != nil)
                model.fpmError = nil
                await pause(600)
                try await click(108, 185)
                try a.setListen(address, extra: "invalid_test_directive = 1")
                try rejected("Invalid configuration blocks restart", containing: "配置检查失败") {
                    _ = try manager.perform(.restart, expected: running)
                }
                try check("Original master survived", manager.snapshot()[first.id]?.pid == running.pid)
                try a.setListen(address)
                try await click(809, 118)
                let restarted = model.fpmStatus(first)
                try check("Restart via button changed PID", restarted.state == .running && restarted.pid != running.pid)
                try rejected("Stale stop cannot target new master", containing: "状态已变化") {
                    _ = try manager.perform(.stop, expected: running)
                }
                try b.setListen(b.socketPath)
                model.refreshFPM(force: true)
                try await click(108, 131)
                try check("Browse without changing the default", model.current?.id == second.id && model.data.selected == first.id)
                try await click(741, 118)
                let socket = model.fpmStatus(second)
                try check("Independent Unix socket and TCP", socket.state == .running && socket.listeners == [b.socketPath] &&
                          model.fpmStatus(first).pid == restarted.pid)
                try screenshot("dual")
                try await click(809, 118)
                let nextSocket = model.fpmStatus(second)
                try check("Socket restart after quiet preflight", nextSocket.state == .running && nextSocket.pid != socket.pid &&
                          nextSocket.listeners == [b.socketPath])
                try b.setListen(address)
                try rejected("Occupied port blocks restart", containing: first.id) {
                    _ = try manager.perform(.restart, expected: nextSocket)
                }
                try check("Both masters survived", manager.snapshot()[first.id]?.pid == restarted.pid &&
                          manager.snapshot()[second.id]?.pid == nextSocket.pid)
                try b.setListen(b.socketPath)
                try await click(877, 118)
                try check("Stop button affects only the viewed PHP", model.fpmStatus(second).state == .stopped &&
                          manager.snapshot()[first.id]?.pid == restarted.pid)
                let fresh = Model(backend: local, fpmResolver: resolve)
                fresh.data = inventory
                try await settle(fresh)
                try check("Fresh model finds existing launchd job", fresh.fpmStatus(first).pid == restarted.pid)
                fresh.controlFPM(.stop, in: first)
                fresh.controlFPM(.start, in: second)
                fresh.browse(second.id)
                try await settle(fresh)
                model.refreshFPM(force: true)
                try await settle(model)
                try check("Concurrent commands blocked, refresh notices external stop",
                          model.fpmStatus(first).state == .stopped && model.fpmStatus(second).state == .stopped)
                try verifyPortFiles(a, b, manager: manager)
                model.refreshFPM(force: true)
                model.browse(second.id)
                try await settle(model)
                let originalA = try Data(contentsOf: a.pool), originalB = try Data(contentsOf: b.pool)
                let (cancel, cancelSheet) = try await openPorts()
                try check("Editor pinned to selected version", cancel.target.version == second.id && !cancel.canSave)
                model.browse(first.id)
                try check("Cannot retarget the port editor", model.browsingID == second.id)
                try await enterPort("65536", in: cancelSheet)
                try check("Invalid port disabled", cancel.input == "65536" && !cancel.canSave)
                try await click(424, 168, in: cancelSheet)
                try check("Suggestion fills input", cancel.canSave && cancel.port == cancel.suggested)
                try await click(394, cancelSheet.contentView!.bounds.height - 32, in: cancelSheet)
                try check("Cancel keeps config and service", try model.portSession == nil && Data(contentsOf: b.pool) == originalB &&
                          manager.snapshot()[second.id]?.state == .stopped)
                model.controlFPM(.start, in: first)
                try await settle(model)
                let firstRunning = model.fpmStatus(first)
                try check("First PHP occupies original port", firstRunning.running && firstRunning.pid != nil)
                let (start, startSheet) = try await openPorts()
                try await click(423, 168, in: startSheet)
                try await click(31, 253, in: startSheet)
                try check("Start after save is opt-in", start.startAfterSaving && start.canSave)
                let changed = start.port!
                try await click(448, startSheet.contentView!.bounds.height - 32, in: startSheet)
                let parallel = model.fpmStatus(second)
                try check("Save and start on a different port " + start.problem, model.portSession == nil &&
                          parallel.state == .running && parallel.addresses == "127.0.0.1:\(changed)" &&
                          manager.snapshot()[first.id]?.pid == firstRunning.pid)
                model.notice = ""
                await pause()
                try screenshot("parallel")
                let (edit, editSheet) = try await openPorts()
                try check("Running service requires explicit restart", edit.running && edit.button == "保存并重启")
                try screenshot("edit-running", editSheet.contentView)
                let occupied = String(FPMEndpoint(firstRunning.addresses)!.port)
                try await enterPort(occupied, in: editSheet)
                try await click(449, editSheet.contentView!.bounds.height - 32, in: editSheet)
                try check("Occupied port keeps both services", edit.problem.contains(first.id) &&
                          manager.snapshot()[second.id]?.pid == parallel.pid && manager.snapshot()[first.id]?.pid == firstRunning.pid)
                try screenshot("port-error", editSheet.contentView)
                let manual = try FPMFixture.tcpAddress()
                try await enterPort(String(FPMEndpoint(manual)!.port), in: editSheet)
                try check("Typing new port permits retry", edit.canSave && edit.problem.isEmpty)
                try await click(448, editSheet.contentView!.bounds.height - 32, in: editSheet)
                let updated = model.fpmStatus(second)
                try check("Manual save restarts only selected version " + edit.problem,
                          try model.portSession == nil && updated.running && updated.pid != parallel.pid &&
                          updated.addresses == manual && manager.snapshot()[first.id]?.pid == firstRunning.pid &&
                          Data(contentsOf: a.pool) == originalA)
                model.controlFPM(.stop, in: second)
                try await settle(model)
                model.controlFPM(.stop, in: first)
                try await settle(model)
                try check("Port persists after stop and rescan", manager.snapshot()[second.id]?.addresses == manual &&
                          model.fpmStatus(first).state == .stopped && model.fpmStatus(second).state == .stopped)
                try check("User default unchanged", LocalPHP().defaultVersion == live.selected)
                let remaining = try FPMCommand.jobs(labels: Set(targets.map(\.label)))
                try check("No private launchd jobs left", remaining.isEmpty)
                print("All PHP-FPM checks passed.")
                exit(0)
            } catch {
                print(error.localizedDescription)
                exit(1)
            }
        }
        app.run()
    }
}
