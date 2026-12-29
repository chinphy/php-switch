import SwiftUI
import AppKit

struct Dashboard: View {
    @ObservedObject var model: Model

    var body: some View {
        HStack(spacing: 0) {
            VersionSidebar(model: model)
            Rectangle().fill(Palette.line).frame(width: 1)
            if let runtime = model.current {
                VStack(alignment: .leading, spacing: 0) {
                    RuntimeHeader(model: model, runtime: runtime)
                    Divider()
                    FPMBar(model: model, runtime: runtime).id(runtime.id)
                    if !model.issue.isEmpty || !model.data.warnings.isEmpty {
                        Label(model.issue.isEmpty ? model.data.warnings.joined(separator: "  ") : model.issue,
                              systemImage: "exclamationmark.triangle")
                            .font(.callout).foregroundStyle(.orange).lineLimit(2)
                            .help(model.issue.isEmpty ? model.data.warnings.joined(separator: "\n") : model.issue)
                            .padding(.horizontal, 22).padding(.top, 12)
                    }
                    ExtensionList(model: model, runtime: runtime)
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                VStack(spacing: 14) {
                    if model.busy || (!model.hasScanned && model.issue.isEmpty) {
                        ProgressView()
                        Text("正在检测本机 PHP 版本…")
                    } else if model.issue.isEmpty {
                        Image(systemName: "terminal").font(.system(size: 36)).foregroundStyle(Palette.tint)
                        Text("安装第一个 PHP 版本").font(.title2.bold())
                        Text("选择 Homebrew 提供的版本，安装后即可在这里管理扩展。")
                            .foregroundStyle(Palette.secondary)
                        Button("安装 PHP…") { model.managePHP(.install) }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    } else {
                        Image(systemName: "exclamationmark.triangle").font(.title).foregroundStyle(.orange)
                        Text(model.issue).multilineTextAlignment(.center).textSelection(.enabled)
                        Button("重新检测") { model.refresh() }
                    }
                }.padding(32).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 822, minHeight: 540)
        .background(Palette.pane.ignoresSafeArea())
        .tint(Palette.tint)
        .extensionErrorAlert(model, detail: false)
        .alert("PHP-FPM 操作未完成", isPresented: Binding(
            get: { model.fpmError != nil }, set: { if !$0 { model.fpmError = nil } }
        )) {
            Button("好", role: .cancel) { model.fpmError = nil }
        } message: {
            Text(model.fpmError ?? "")
        }
        .sheet(item: $model.portSession) { session in FPMPortSheet(model: model, session: session) }
        .sheet(isPresented: $model.terminalSetup) { TerminalSetup(model: model) }
        .sheet(item: $model.brewSession) { session in BrewSheet(model: model, session: session) }
        .sheet(item: $model.packageRoute) { route in PackageSheet(model: model, route: route) }
        .sheet(item: $model.detail) { detail in ModuleDetail(model: model, detail: detail) }
        .alert("取消默认 PHP 版本？", isPresented: $model.resetPrompt) {
            Button("保留", role: .cancel) {}
            Button("取消默认版本") { model.setDefault(nil) }
        } message: {
            Text("新开的终端将按照原有 PATH 查找 PHP。已打开的终端不受影响。")
        }
    }
}

private struct RuntimeHeader: View {
    @ObservedObject var model: Model
    let runtime: Runtime
    private var isDefault: Bool { runtime.id == model.data.selected }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 12) {
                    Text("PHP " + runtime.version).font(.system(size: 25, weight: .bold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.72).foregroundStyle(Palette.ink)
                    if isDefault {
                        Label("默认版本", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.tint)
                            .padding(.horizontal, 8).frame(height: 23)
                            .background(Palette.tint.opacity(0.09), in: Capsule()).fixedSize()
                            .help("已配置的终端将使用 PHP " + runtime.version + "。可在「管理」中查看终端设置")
                    } else {
                        Button { model.setDefault(runtime.id) } label: {
                            Text("设为默认").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.tint)
                                .padding(.horizontal, 10).frame(height: 25)
                                .background(Palette.selected, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(model.busy)
                            .help("设为默认 PHP。首次使用请在「管理」中查看终端设置")
                            .accessibilityLabel("将 PHP " + runtime.version + " 设为默认")
                    }
                }
                Button { model.copy(runtime.php.path) } label: {
                    HStack(spacing: 7) {
                        Text(runtime.php.path).font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1).truncationMode(.middle)
                        Image(systemName: "doc.on.doc").font(.system(size: 11))
                    }.foregroundStyle(Palette.secondary).contentShape(Rectangle())
                }.buttonStyle(.plain).help("复制路径\n" + runtime.php.path)
                    .accessibilityLabel("复制 PHP 路径 " + runtime.php.path)
            }
            Spacer(minLength: 0)
            if let ini = runtime.ini {
                Button { NSWorkspace.shared.activateFileViewerSelecting([ini]) } label: {
                    Label("php.ini", systemImage: "doc.text").modifier(ToolLabel())
                }.buttonStyle(.plain).help("在访达中显示 " + ini.path)
            }
            Button { NSWorkspace.shared.open(runtime.directory) } label: {
                Label("扩展目录", systemImage: "folder").modifier(ToolLabel())
            }.buttonStyle(.plain).help(runtime.directory.path)
                .disabled(!FileManager.default.fileExists(atPath: runtime.directory.path))
            Menu { VersionActions(model: model, runtime: runtime) } label: {
                HStack(spacing: 5) {
                    Text("管理")
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }.modifier(ToolLabel()).contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("管理 PHP " + runtime.id).help("升级、卸载 PHP 或管理默认版本")
        }.padding(.horizontal, 23).frame(height: 91)
    }
}

private struct ToolLabel: ViewModifier {
    func body(content: Content) -> some View {
        content.font(.system(size: 12.5, weight: .medium)).foregroundStyle(Palette.ink)
            .fixedSize().padding(.horizontal, 11).frame(height: 29)
            .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(Palette.line) }
    }
}
