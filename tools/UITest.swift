import SwiftUI
import AppKit
@main
struct UITest {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let live = LocalPHP()
        let box = try Fixture()
        let local = box.local
        let model = Model(backend: local)
        let snapshot = try live.scan()
        let first = snapshot.version(box.primary)!
        let second = snapshot.version(box.secondary)!
        try local.changeDefault(second.id)
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 930, height: 708), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.title = "PHP Switch Test"
        let view = NSHostingView(rootView: Dashboard(model: model).onAppear { model.refreshIfNeeded() })
        win.contentView = view
        win.setContentSize(NSSize(width: 930, height: 708))
        win.setFrameOrigin(NSPoint(x:-4300,y:-4100))
        win.orderBack(nil)
        Task { @MainActor in
            func pause(_ ms: Int) async {
                try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
            }
            @MainActor func click(_ x: CGFloat, _ y: CGFloat, in sheet: NSWindow? = nil) {
                let win = sheet ?? win
                let pt = NSPoint(x: x, y: win.contentView!.bounds.height - y)
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    app.postEvent(event, atStart: false)
                }
            }
            @MainActor func snapshotView(_ source: NSView, _ path: String) {
                source.layoutSubtreeIfNeeded()
                source.displayIfNeeded()
                let rep = source.bitmapImageRepForCachingDisplay(in: source.bounds)!
                source.cacheDisplay(in: source.bounds, to: rep)
                let img = rep.representation(using: .png, properties: [:])!
                try! img.write(to: URL(fileURLWithPath: path))
            }
            var good = true
            func check(_ msg: String, _ predicate: Bool) {
                print(msg, predicate ? "OK" : "FAIL")
                if !predicate { good = false }
                fflush(stdout)
            }
            @MainActor func settle() async {
                await pause(400)
                for _ in 0..<100 where model.busy { await pause(100) }
                if let error = model.extensionError { print(error) }
                await pause(220)
            }
            await settle()
            check("Start on default", model.data.selected == second.id && model.browsingID == second.id)
            check("Only current modules", model.filtered.count == second.modules.count)
            click(418, 170 + FPMBar.height)
            await pause(260)
            check("Enabled filter", model.filter == .enabled && model.filtered.allSatisfy(\.loaded))
            click(488, 170 + FPMBar.height)
            await pause(260)
            check("Inactive filter", model.filter == .disabled && model.filtered.contains(where: { $0.id == "redis" }))
            click(354, 170 + FPMBar.height)
            await pause(260)
            check("Manageable filter", model.filter == .editable && model.filtered.allSatisfy { $0.edit != nil })
            click(284, 170 + FPMBar.height)
            await pause(190)
            check("All filter", model.filter == .all)
            model.search = "ReDis"
            await pause(180)
            check("Search in PHP 8.2", model.filtered.map(\.id) == ["redis"] && model.filtered.first?.loaded == false)
            click(111, 132)
            await pause(280)
            check("Browsing preserves terminal default", model.current?.id == first.id && local.defaultVersion == second.id)
            check("Same query in PHP 8.5", model.filtered.map(\.id) == ["redis"] && model.filtered.first?.loaded == true)
            model.search = "5.0.3"
            await pause(160)
            check("No version from other PHP", model.filtered.isEmpty)
            model.search = "6.3.3"
            await pause(160)
            check("Current extension version", model.filtered.map(\.id) == ["swoole"])
            model.search = ""
            click(108, 683)
            await pause(240)
            check("Jump to terminal default", model.current?.id == second.id)
            click(111, 132)
            await pause(260)
            click(418, 34)
            await settle()
            check("Explicit change of default", model.data.selected == first.id && local.defaultVersion == first.id)
            check("User settings intact", live.defaultVersion == snapshot.selected)
            click(111, 186)
            await pause(290)
            check("Browse PHP 8.2", model.current?.id == second.id && local.defaultVersion == first.id)
            model.refresh()
            await settle()
            check("Refresh preserves selection", model.browsingID == second.id)
            click(829, 300 + FPMBar.height)
            await settle()
            check("Redis enabled in viewed version", model.data.versions[1].modules["redis"]?.loaded == true)
            click(829, 300 + FPMBar.height)
            await settle()
            check("Redis disabled in viewed version", model.data.versions[1].modules["redis"]?.loaded == false)
            check("PHP 8.5 Redis unchanged", model.data.versions[0].modules["redis"]?.loaded == true)
            click(349, 257 + FPMBar.height)
            await pause(1000)
            check("Swoole details", model.detail?.id == "swoole" && model.detail?.version == second.id)
            if let sheet = win.attachedSheet, let content = sheet.contentView {
                snapshotView(content, "detail.png")
                click(566, 37, in: sheet)
                await settle()
                snapshotView(content, "detail-off.png")
                check("Disable Swoole in details", model.data.versions[1].modules["swoole"]?.loaded == false)
                click(566, 37, in: sheet)
                await settle()
                check("Enable Swoole in details", model.data.versions[1].modules["swoole"]?.loaded == true)
                check("PHP 8.5 Swoole unchanged", model.data.versions[0].modules["swoole"]?.loaded == true)
            } else { check("Detail sheet", false) }
            snapshotView(view, "test-window.png")
            box.cleanup()
            exit(good ? 0 : 1)
        }
        app.run()
    }
}
