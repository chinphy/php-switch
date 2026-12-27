import SwiftUI
import AppKit

@main @MainActor
struct PackageUITests {
    static func main() throws {
        let app = NSApplication.shared
        let background = CommandLine.arguments.contains("--background")
        app.setActivationPolicy(background ? .accessory : .regular)
        let usePIE = CommandLine.arguments.contains("--pie")
        let source = usePIE ? "PIE" : "PECL"
        let box = try PackageFixture()
        let model = Model(backend: box.backend)
        model.data = try box.backend.scan()
        try box.validate(model.data)
        let size = NSSize(width: 930, height: 708)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "PHP Switch · Package UI Tests"
        window.contentView = NSHostingView(rootView: Dashboard(model: model))
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -4100, y: -4100))
        if background { window.orderBack(nil) }
        else { window.makeKeyAndOrderFront(nil) }
        Task { @MainActor in
            var passed = false
            defer { box.cleanup(); exit(passed ? 0 : 1) }

            func pause(_ ms: Int) async {
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            }
            func check(_ title: String, _ result: Bool) throws {
                guard result else { throw LocalError(title) }
                print("OK", title); fflush(stdout)
            }
            @MainActor func click(_ win: NSWindow, _ x: CGFloat, _ y: CGFloat) async {
                let pos = NSPoint(x: x, y: win.contentView!.bounds.height - y)
                for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: kind, location: pos, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    app.postEvent(event, atStart: false)
                }
                await pause(250)
            }
            @MainActor func sheet(_ parent: NSWindow, line: Int = #line) async throws -> NSWindow {
                await pause(430)
                guard let sheet = parent.attachedSheet else { throw LocalError("No sheet at \(line), parent \(parent.windowNumber), actual \(window.attachedSheet?.windowNumber ?? 0)") }
                return sheet
            }
            @MainActor func capture(_ win: NSWindow, _ label: String) {
                guard let view = win.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                let png = rep.representation(using: .png, properties: [:])
                try? png?.write(to: URL(fileURLWithPath: label + ".png"))
            }
            @MainActor func type(_ win: NSWindow, _ x: CGFloat, _ y: CGFloat, _ text: String) async throws {
                await click(win, x, y)
                guard let editor = win.firstResponder as? NSTextView else {
                    throw LocalError("No text field at \(x) \(y) \(String(describing: win.firstResponder))")
                }
                editor.selectAll(nil)
                editor.insertText(text, replacementRange: editor.selectedRange())
                await pause(300)
            }
            @MainActor func start(_ win: NSWindow, _ x: CGFloat, _ y: CGFloat) async throws {
                try box.validate(model.data)
                for _ in 0..<30 {
                    await click(win, x, y)
                    if model.busy { break }
                    await pause(600)
                }
                try check("Package job started", model.busy && PackageSession.executing)
            }
            @MainActor func settle() async throws {
                for _ in 0..<900 where model.busy { await pause(200) }
                try check("Job finished", !model.busy && !PackageSession.executing)
                await pause(450)
                try box.validate(model.data)
            }
            @MainActor func installed(_ id: String) -> String? {
                model.data.versions.first { $0.id == id }?.modules["apcu"]?.version
            }
            do {
                await pause(640)
                await click(window, 851, 125 + FPMBar.height)
                let install = try await sheet(window)
                try check("Install in default PHP", model.packageRoute?.version == box.b && model.packageRoute?.action == .install)
                let keyword = usePIE ? "apcu/apcu" : "apcu"
                if usePIE { await click(install, 589, 32) }
                try await type(install, 92, 103, keyword)
                await pause(2300)
                try await type(install, 392, 186, "5.1.27")
                try await type(install, 92, 103, "___missing")
                await click(install, 697, 479)
                try check("No stale install after failed search", !model.busy && installed(box.b) == nil)
                try await type(install, 92, 103, keyword)
                try await type(install, 398, 186, "199.0.99")
                await click(install, 697, 479)
                try check("Unknown release disabled", !model.busy)
                try await type(install, 398, 186, "5.1.27")
                try await start(install, 697, 479)
                await pause(2600)
                await click(install, 699, 479)
                try await settle()
                try check("Cancelled before writing", installed(box.b) == nil && model.notice.contains("停止"))
                try await start(install, 697, 479)
                try await settle()
                try check("Installed exact APCu 5.1.27 via " + source, installed(box.b) == "5.1.27" &&
                          installed(box.a) == nil && model.notice.contains(source))
                await click(install, 709, 479)
                await pause(500)
                model.search = "apcu"
                await pause(340)
                await click(window, 105, 130)
                try check("Other PHP has no APCu", model.filtered.isEmpty && model.current?.id == box.a)
                await click(window, 850, 125 + FPMBar.height)
                _ = try await sheet(window)
                try check("Install targets viewed PHP", model.packageRoute?.version == box.a && model.data.selected == box.b)
                model.packageRoute = nil
                await pause(600)
                await click(window, 105, 186)
                try check("Return to the same search", model.filtered.map(\.id) == ["apcu"])
                await click(window, 347, 257 + FPMBar.height)
                let detail = try await sheet(window)
                try check("Open package detail", model.detail?.id == "apcu" && model.detail?.version == box.b)
                await click(detail, 481, 431)
                let upgrade = try await sheet(detail)
                try await type(upgrade, 133, 187, "5.1.28")
                if usePIE {
                    await click(upgrade, 376, 32)
                    await pause(820)
                    try check("PIE package chooser", upgrade.contentView!.bounds.width > 730)
                }
                try await start(upgrade, usePIE ? 692 : 482, 479)
                try await settle()
                try check("Updated in the same PHP", installed(box.b) == "5.1.28" && installed(box.a) == nil && model.notice.contains(source))
                await click(upgrade, usePIE ? 710 : 501, 479)
                await pause(1100)
                try check("Returned to detail", window.attachedSheet === detail && detail.attachedSheet == nil)
                await click(detail, 618, 435)
                let prompt = try await sheet(detail)
                await click(prompt, 402, 358)
                await pause(560)
                try check("Cancel uninstall", detail.attachedSheet == nil && installed(box.b) == "5.1.28")
                await click(detail, 618, 435)
                let remove = try await sheet(detail)
                try box.validate(model.data)
                if background {
                    // A locked screen cannot activate a destructive control. Exercise
                    // the session in the isolated fixture and identify the skipped click.
                    await click(remove, 402, 358)
                    await pause(550)
                    try check("Dismissed confirmation", detail.attachedSheet == nil)
                    let target = model.data.version(box.b)!
                    let session = PackageSession(route: PackageRoute(.remove, runtime: target, name: "apcu"))
                    print("Background test: verifying removal via PackageSession without pressing the destructive button")
                    session.submit(session.request(target)!, model: model)
                    try check("Uninstall session started", model.busy)
                } else {
                    // macOS requires a foreground window for destructive buttons.
                    let previous = NSWorkspace.shared.frontmostApplication
                    for _ in 0..<3 where !NSApp.isActive || !remove.isKeyWindow {
                        NSApp.activate(ignoringOtherApps: true)
                        remove.makeKeyAndOrderFront(nil)
                        await pause(410)
                    }
                    try check("Confirmation window active", NSApp.isActive && remove.isKeyWindow)
                    await click(remove, 484, 358)
                    if NSApp.isActive, let previous { _ = previous.activate(options: []) }
                }
                try await settle()
                try check("Confirmed uninstall", installed(box.b) == nil && installed(box.a) == nil && model.data.selected == box.b)
                if !background { await click(remove, 505, 358) }
                await pause(450)
                try check("Rescan after uninstall", try box.backend.scan().versions.allSatisfy { $0.modules["apcu"] == nil })
                passed = true
            } catch {
                print("FAILED", error.localizedDescription, model.notice)
                capture(window.attachedSheet?.attachedSheet ?? window.attachedSheet ?? window, "problem")
            }
        }
        app.run()
    }
}
