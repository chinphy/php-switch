import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if Model.fpmExecuting {
            let alert = NSAlert()
            alert.messageText = "正在操作 PHP-FPM"
            alert.informativeText = "请等待服务状态确认后再退出。"
            alert.runModal()
            return .terminateCancel
        }
        if BrewSession.executing {
            let alert = NSAlert()
            alert.messageText = "Homebrew 正在处理 PHP"
            alert.informativeText = "请等待 Homebrew 完成操作并验证版本，再退出应用。"
            alert.runModal()
            return .terminateCancel
        }
        if PackageSession.executing {
            let alert = NSAlert()
            alert.messageText = "扩展操作仍在进行"
            alert.informativeText = "请先在操作窗口取消构建，或等待验证结束后再退出。"
            alert.runModal()
            return .terminateCancel
        }
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
enum Launcher {
    @MainActor static func main() {
        // A terminal can ask for its PATH prefix without opening a window,
        // loading extensions, or starting the service monitor.
        if CommandLine.arguments.dropFirst().elementsEqual(["--default-path"]) {
            let local = LocalPHP()
            if let version = local.defaultVersion, let php = try? local.binary(for: version) {
                print(LocalPHP.pathPrefix(for: php))
            }
            return
        }
        PHPSwitchApp.main()
    }
}

struct PHPSwitchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = Model()
    var body: some Scene {
        Window("PHP Switch", id: "php-switch") {
            Dashboard(model: model)
                .onAppear { model.refreshIfNeeded() }
                .task {
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .seconds(4)) } catch { return }
                        if !model.busy, !model.sheetOpen, NSApp.orderedWindows.contains(where: { $0.occlusionState.contains(.visible) }) {
                            model.refreshFPM()
                        }
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshIfNeeded()
                }
        }
        .defaultSize(width: 980, height: 708)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("PHP") {
                Button("安装 PHP…") { model.managePHP(.install) }.keyboardShortcut("i")
                    .disabled(model.busy || model.sheetOpen)
                if let runtime = model.current {
                    FPMMenu(model: model, runtime: runtime)
                    BrewVersionActions(model: model, runtime: runtime)
                }
                Divider()
                Button("查找 PHP 版本") { model.findVersionRequest += 1 }.keyboardShortcut("k")
                    .disabled(model.sheetOpen || model.data.versions.isEmpty)
                Button("上一个 PHP 版本") { model.stepVersion(-1) }
                    .keyboardShortcut(.upArrow, modifiers: [.option, .command])
                    .disabled(model.sheetOpen || model.shownVersions.isEmpty)
                Button("下一个 PHP 版本") { model.stepVersion(1) }
                    .keyboardShortcut(.downArrow, modifiers: [.option, .command])
                    .disabled(model.sheetOpen || model.shownVersions.isEmpty)
                Button("查看默认版本") {
                    if let id = model.data.selected { model.browse(id, clearingSearch: true) }
                }.disabled(model.sheetOpen || model.data.version(model.data.selected) == nil)
                Divider()
                Button("安装扩展…") { model.installPackage() }.keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(model.current == nil || model.busy || model.sheetOpen)
                Button("搜索扩展") { model.findRequest += 1 }.keyboardShortcut("f")
                    .disabled(model.sheetOpen || model.current == nil)
                Button("刷新版本、服务和扩展") { model.refresh() }.keyboardShortcut("r")
                    .disabled(model.busy || model.sheetOpen)
                Divider()
                Button("将当前查看的版本设为默认") {
                    if let id = model.browsingID { model.setDefault(id) }
                }.disabled(model.busy || model.current == nil || model.browsingID == model.data.selected || model.sheetOpen)
                Button("终端设置…") { model.terminalSetup = true }
                    .disabled(model.busy || model.sheetOpen)
                Button("取消默认版本…") { model.resetPrompt = true }
                    .disabled(model.busy || model.sheetOpen || model.data.selected == nil)
            }
        }
    }
}
