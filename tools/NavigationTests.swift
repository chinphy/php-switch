import AppKit
import SwiftUI

@main @MainActor
struct NavigationTests {
    static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let live = try LocalPHP().scan()
        let before = LocalPHP().defaultVersion
        let mock = NavigationFixture.inventory(from: live)
        let model = Model(backend: NavigationFixture.backend)
        model.data = NavigationFixture.inventory(from: live, selected: NavigationFixture.ids.last)
        let size = NSSize(width: 980, height: 708)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        let view = NSHostingView(rootView: Dashboard(model: model))
        window.contentView = view
        window.setContentSize(size)
        window.setFrameOrigin(.init(x: -4210, y: -4100))
        window.orderBack(nil)
        Task { @MainActor in
            func pause(_ ms: Int = 350) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
            func check(_ name: String, _ condition: Bool) throws {
                if !condition { throw LocalError("FAILED " + name) }
                print("OK", name); fflush(stdout)
            }
            @MainActor func click(_ x: CGFloat, _ y: CGFloat) async {
                let location = NSPoint(x: x, y: view.bounds.height - y)
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                    app.postEvent(event, atStart: false)
                }
                await pause()
            }
            do {
                await pause(600)
                try check("Initial selection and 14 versions", model.current?.id == NavigationFixture.ids.last &&
                          model.shownVersions.count == 14)
                await click(114, 572)
                try check("Revealed a saved default near the end", model.browsingID == "5.6.40")
                model.data = Inventory()
                model.data = mock
                await pause()
                try check("Saved default", model.browsingID == "8.2.31")
                for id in NavigationFixture.ids {
                    model.browse(id)
                    try check("Only PHP " + id, model.filtered.count == mock.version(id)?.modules.count &&
                              model.browsingID == id && model.data.selected == "8.2.31")
                }
                window.setContentSize(.init(width: 822, height: 540))
                await pause(680)
                try check("Minimum width unchanged", view.bounds.width == 822 && view.bounds.height == 540)
                await click(118, 405)
                try check("Bottom rows visible after resize", model.browsingID == "5.6.40")
                model.stepVersion(1)
                try check("Next version", model.browsingID == "5.5.38")
                model.stepVersion(1)
                try check("Stable at last version", model.browsingID == "5.5.38")
                model.versionSearch = "php@8.5"
                await pause(440)
                try check("Filter by version without changing selection", model.shownVersions.map(\.id) == ["8.5.4"] &&
                          model.browsingID == "5.5.38")
                await click(108, 131)
                try check("Clicked filtered version", model.browsingID == "8.5.4")
                model.search = "SwOoLe"
                try check("8.5 Swoole version", model.filtered.first?.version == "6.3.3")
                await click(112, 517)
                try check("Jump clears sidebar search", model.versionSearch.isEmpty && model.current?.id == "8.2.31" &&
                          model.filtered.first?.version == "5.0.3")
                model.versionSearch = "unavailable"
                await pause()
                try check("No version search results", model.shownVersions.isEmpty && model.current?.id == "8.2.31")
                model.versionSearch = ""
                model.clearFilters()
                model.browse("8.5.4")
                await click(752, 126 + FPMBar.height)
                try check("Install pinned to viewed PHP", model.packageRoute?.version == "8.5.4")
                model.browse("7.4.33")
                try check("Cannot retarget an open sheet", model.browsingID == "8.5.4")
                model.packageRoute = nil
                await pause(700)
                model.data = mock
                try check("Refresh preserves viewed PHP", model.browsingID == "8.5.4")
                model.data.versions.removeAll { $0.id == "8.5.4" }
                try check("Removed PHP falls back to default", model.browsingID == "8.2.31")
                model.data = Inventory()
                model.data = Inventory(versions: [mock.versions[0]])
                try check("Single PHP without saved default", model.browsingID == mock.versions[0].id && model.data.selected == nil)
                try check("User default unchanged", LocalPHP().defaultVersion == before)
                try await verifySources(mock.version("8.2.31")!)
                print("Navigation checks passed.")
                exit(0)
            } catch {
                print(error.localizedDescription, "viewed:", model.browsingID ?? "nil")
                exit(1)
            }
        }
        app.run()
    }

    static func verifySources(_ target: Runtime) async throws {
        let session = PackageSession(route: PackageRoute(.upgrade, runtime: target, name: "swoole"))
        session.versionInput = "5.0.3"
        session.changeSource(.pie)
        guard session.name == "swoole/swoole", session.versionInput == "5.0.3", session.selected == nil else {
            throw LocalError("PIE selection lost the requested version")
        }
        await session.loadVersions(session.name)
        guard session.lookupError.isEmpty, session.selected == nil, session.selectionError?.contains("5.0.3") == true else {
            throw LocalError("PIE unavailable version check failed: " + session.lookupError)
        }
        session.changeSource(.pecl)
        await session.loadVersions(session.name)
        guard session.selected?.version == "5.0.3", session.request(target)?.package.id == "swoole" else {
            throw LocalError("PECL version was not restored: " + session.lookupError)
        }
        print("OK Explicit version retained when switching sources")
        let choose = PackageSession(route: PackageRoute(.install, runtime: target))
        choose.query = "swow"
        choose.selectSearchResult()
        choose.changeSource(.pie)
        guard choose.name == "swow/swow-extension" else { throw LocalError("Missing PIE-only package") }
        choose.query = "Redis"
        choose.selectSearchResult()
        guard choose.name == "phpredis/phpredis" else { throw LocalError("Wrong Redis package") }
        choose.query = "phpredis/phpredis"
        choose.selectSearchResult()
        guard choose.matchesSearch else { throw LocalError("Full package lookup failed") }
        print("OK Search by extension and Composer package")
    }
}
