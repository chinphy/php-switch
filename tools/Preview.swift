import Foundation
import AppKit
import SwiftUI
@main
struct Preview {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = Model()
        model.data = try model.backend.scan()
        let mode = CommandLine.arguments.dropFirst().first ?? "light"
        let small = mode == "small"
        let rect = NSRect(x: 0, y: 0, width: small ? 842 : 930, height: small ? 560 : 708)
        let win = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        win.title = "PHP Switch"
        win.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        if mode == "dark" { model.filter = .enabled }
        if mode == "manage" { model.filter = .editable }
        if small { model.search = "redis" }
        let view = NSHostingView(rootView: Dashboard(model: model))
        win.contentView = view
        win.setContentSize(rect.size)
        win.setFrameOrigin(NSPoint(x: -4300, y: -4000))
        win.orderBack(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            let img = rep.representation(using: .png, properties: [:])!
            try! img.write(to: URL(fileURLWithPath: mode + ".png"))
            print("saved", view.bounds, mode)
            exit(0)
        }
        app.run()
    }
}
