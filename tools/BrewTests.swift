import AppKit
import SwiftUI

@main @MainActor
struct BrewTests {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let fixture = try BrewFixture()
        let model = Model(backend: fixture.local, homebrew: fixture.brew)
        model.data = try fixture.local.scan(allowEmpty: true)
        let size = NSSize(width: 930, height: 708)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: Dashboard(model: model))
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -4210, y: -4100))
        window.orderBack(nil)
        Task {
            do { try await run(fixture, model: model, window: window); exit(0) }
            catch { print("FAILED", error.localizedDescription, model.brewSession?.message ?? ""); exit(1) }
        }
        app.run()
    }

    static func check(_ name: String, _ value: Bool) throws {
        guard value else { throw LocalError(name) }
        print("OK", name); fflush(stdout)
    }

    static func pause(_ ms: Int = 330) async {
        try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
    }

    static func click(_ window: NSWindow, _ x: CGFloat, _ y: CGFloat) async {
        let location = NSPoint(x: x, y: window.contentView!.bounds.height - y)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            NSApp.postEvent(event, atStart: false)
        }
        await pause()
    }

    static func answer(_ parent: NSWindow, _ title: String) async throws {
        func buttons(_ view: NSView) -> [NSButton] {
            var result = [NSButton]()
            if let button = view as? NSButton { result.append(button) }
            for child in view.subviews { result += buttons(child) }
            return result
        }
        await pause(680)
        guard let sheet = parent.attachedSheet, let alert = sheet.attachedSheet,
              let root = alert.contentView, let button = buttons(root).first(where: { $0.title == title }) else {
            throw LocalError("Missing confirmation button " + title)
        }
        button.performClick(nil)
        await pause(600)
        try check("Dialog dismissed by " + title, sheet.attachedSheet == nil)
    }

    static func run(_ f: BrewFixture, model: Model, window: NSWindow) async throws {
        func wait(_ expected: BrewSession.Phase) async throws -> BrewSession {
            for _ in 0..<800 {
                if let session = model.brewSession {
                    if session.phase == .failed { throw LocalError(session.message) }
                    if session.phase == expected { await pause(370); return session }
                }
                await pause(120)
            }
            throw LocalError("Timed out waiting for \(expected)")
        }
        func close() async {
            model.brewSession = nil
            await pause(600)
        }
        let primary = BrewFormula("php")!, legacy = BrewFormula("shivammathur/php/php@7.4")!
        let minor = BrewFormula("php@8.4")!
        try check("Reject non-PHP and unrecognized taps", ["php@8.4;id", "../php", "other/tap/php",
            "php-debug", "--force", "php@8.4\n", "php@8.4.2"].allSatisfy { BrewFormula($0) == nil })
        try check("Empty inventory", model.hasScanned && model.current == nil)
        try f.recipe(primary, "8.5.4")
        try f.recipe(minor, "8.4.28")
        try f.recipe(legacy, "7.4.33")
        await pause(550)
        await click(window, 160, 32)
        let first = try await wait(.choosing)
        try check("Sidebar install and both sources", first.sources.count == 2 && first.selected?.formula == primary)
        first.query = "missing"
        await pause()
        first.check()
        try check("No stale install after search", first.phase == .choosing && first.selected == nil)
        first.query = "8.5"
        await pause()
        guard let sheet = window.attachedSheet else { throw LocalError("Missing install sheet") }
        await click(sheet, 703, 477)
        _ = try await wait(.review)
        try check("Dry run makes no change", model.current == nil && first.plan?.request.version == "8.5.4")
        await click(sheet, 73, 476)
        _ = try await wait(.choosing)
        first.check()
        _ = try await wait(.review)
        await click(sheet, 700, 476)
        _ = try await wait(.complete)
        try check("Installed without global link", model.current?.id == "8.5.4" && model.data.selected == nil &&
            !FileManager.default.fileExists(atPath: f.brew.prefix.appendingPathComponent("bin/php").path))
        await close()
        try f.local.changeDefault("8.5.4")
        model.data = try f.local.scan()
        let stale = f.brew.prefix.appendingPathComponent("opt/php@8.4")
        try FileManager.default.createSymbolicLink(atPath: stale.path, withDestinationPath: "../Cellar/php/8.5.4")
        model.managePHP(.install, query: "8.4")
        let sideBySide = try await wait(.choosing)
        sideBySide.check()
        _ = try await wait(.review)
        try check("Recognizes stale opt alias", sideBySide.plan?.replacesAlias == "8.5.4")
        if let request = sideBySide.plan?.request {
            let bad: Void? = try? BrewManager.verifyPreview("php@8.2 8.4.28", request: request, alias: nil)
            try check("Rejects redirected brew plan", bad == nil)
        }
        sideBySide.submit(model: model)
        _ = try await wait(.complete)
        try check("New version independent, previous default still available", model.current?.id == "8.4.28" &&
            model.data.version("8.5.4") != nil && f.local.defaultVersion == "8.5.4")
        await close()

        guard let original = model.data.version("8.5.4") else { throw LocalError("Lost PHP") }
        model.managePHP(.upgrade, runtime: original)
        _ = try await wait(.current)
        await close()
        try f.recipe(primary, "8.5.5")
        model.managePHP(.upgrade, runtime: original)
        let upgrade = try await wait(.review)
        try check("Patch upgrade with saved default", upgrade.plan?.wasDefault == true)
        upgrade.submit(model: model)
        _ = try await wait(.complete)
        try check("Upgraded and migrated exact default", model.current?.id == "8.5.5" &&
            f.local.defaultVersion == "8.5.5" && model.data.version("8.4.28") != nil)
        await close()

        model.managePHP(.install, query: "7.4")
        let other = try await wait(.choosing)
        try check("Untrusted formula requires consent", other.selected?.formula == legacy && other.selected?.requiresTrust == true)
        guard let picker = window.attachedSheet else { throw LocalError("Missing version picker") }
        await click(picker, 692, 475)
        try await answer(window, "取消")
        try check("Trust prompt starts no install", other.phase == .choosing && model.data.versions.count == 2)
        await click(picker, 692, 475)
        try await answer(window, "信任并检查")
        _ = try await wait(.review)
        let trust = try f.brew.run(["trust", "--json=v1"])
        try check("Trust only the isolated formula", trust.contains(legacy.id) && !trust.contains(#""shivammathur/php""#))
        other.submit(model: model)
        _ = try await wait(.complete)
        try check("Third-party recipe installed", model.current?.id == "7.4.33" && model.data.versions.count == 3)
        await close()

        guard let updated = model.data.version("8.5.5") else { throw LocalError("Upgrade disappeared") }
        model.managePHP(.remove, runtime: updated)
        let remove = try await wait(.review)
        try check("Must choose new default", !remove.canCommit && remove.plan?.needsReplacement == true)
        remove.replacement = .version("8.4.28")
        guard let removal = window.attachedSheet else { throw LocalError("Missing removal sheet") }
        await pause()
        await click(removal, 531, 476)
        try await answer(window, "取消")
        try check("Confirm before uninstall", remove.phase == .review && f.local.defaultVersion == "8.5.5")
        guard let plan = remove.plan else { throw LocalError("No uninstall plan") }
        try verifyRollback(f, remove.manager, plan, remove.replacement)
        await click(removal, 531, 476)
        try await answer(window, "确认卸载")
        _ = try await wait(.complete)
        try check("Replaced default and uninstalled only selected keg", model.data.selected == "8.4.28" &&
            model.data.version("8.5.5") == nil && model.data.versions.count == 2)
        await close()

        model.managePHP(.install, query: "8.5")
        let reinstall = try await wait(.choosing)
        try check("Inactive older build allows same-source installation", reinstall.block == nil)
        reinstall.check()
        _ = try await wait(.review)
        reinstall.submit(model: model)
        _ = try await wait(.complete)
        try check("Reinstalled after upgrade and removal", model.current?.id == "8.5.5")
        await close()

        for id in ["8.5.5", "7.4.33", "8.4.28"] {
            guard let item = model.data.version(id) else { throw LocalError("Missing version " + id) }
            model.managePHP(.remove, runtime: item)
            let job = try await wait(.review)
            if job.plan?.needsReplacement == true { job.replacement = .reset }
            job.submit(model: model, confirmedRemoval: true)
            _ = try await wait(.complete)
            await close()
        }
        try check("Last version removed and default reset", f.local.defaultVersion == nil &&
            model.current == nil && model.data.versions.isEmpty && !model.busy)
        print("Homebrew checks passed.")
    }

    static func verifyRollback(_ f: BrewFixture, _ manager: BrewManager, _ plan: BrewPlan,
                               _ choice: BrewDefault) throws {
        // No write is allowed when the terminal default changed during review.
        try f.local.changeDefault("7.4.33")
        let changed = try? manager.apply(plan, replacement: choice, progress: { _ in })
        let versions = try f.local.scan()
        try check("Reject changed default before uninstall", changed == nil && versions.selected == "7.4.33" &&
                  versions.version("8.5.5") != nil)
        try f.local.changeDefault("8.5.5")

        // Simulate brew becoming unavailable between switching the default and
        // starting uninstall. Only the test prefix's private binary is moved.
        let tool = f.brew.executable, parked = f.root.appendingPathComponent("brew-for-rollback")
        let failed = try? manager.apply(plan, replacement: choice) { _ in
            if f.local.defaultVersion == choice.target {
                try? FileManager.default.moveItem(at: tool, to: parked)
            }
        }
        try FileManager.default.moveItem(at: parked, to: tool)
        let restored = try f.local.scan()
        try check("Failed uninstall restored previous default", failed == nil && restored.selected == "8.5.5" &&
                  restored.version("8.5.5") != nil)
    }
}
