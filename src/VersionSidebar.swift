import AppKit
import SwiftUI

struct SearchField: View {
    let prompt: String
    @Binding var text: String
    let shortcut: String
    let request: Int
    var submit: (() -> Void)?
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
            TextField(prompt, text: $text).textFieldStyle(.plain)
                .font(.system(size: 13)).focused($focused)
                .onSubmit { submit?() }
                .onExitCommand { text = ""; focused = false }
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                }.buttonStyle(.plain).accessibilityLabel("清除" + prompt)
            } else {
                Text(shortcut).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
        .padding(.horizontal, 10).frame(height: 31)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(focused ? Palette.tint.opacity(0.72) : Palette.line) }
        .onChange(of: request) { _, _ in focused = true }
    }
}

struct VersionSidebar: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("PHP 版本").font(.system(size: 17, weight: .bold)).fixedSize()
                Text(String(model.data.versions.count)).font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.secondary).padding(.horizontal, 6).padding(.vertical, 2).fixedSize()
                    .background(Palette.line.opacity(0.8), in: Capsule())
                Spacer(minLength: 2)
                Button { model.managePHP(.install) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                        Text("安装").font(.system(size: 12, weight: .semibold))
                    }.foregroundStyle(Palette.tint).fixedSize().padding(.horizontal, 6).frame(height: 26)
                        .background(Palette.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.busy)
                    .accessibilityLabel("通过 Homebrew 安装 PHP").help("安装 PHP（⌘I）")
                if model.busy && model.updating == nil && model.fpmOperation == nil {
                    ProgressView().controlSize(.small).frame(width: 27, height: 27)
                } else {
                    Button { model.refresh() } label: {
                        Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Palette.secondary).frame(width: 27, height: 27).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(model.busy)
                        .accessibilityLabel("刷新版本、服务和扩展").help("重新检测 PHP、PHP-FPM 和扩展（⌘R）")
                }
            }.frame(height: 30).padding(.leading, 18).padding(.trailing, 12).padding(.top, 18)
            SearchField(prompt: "搜索 PHP 版本", text: $model.versionSearch, shortcut: "⌘K",
                        request: model.findVersionRequest) {
                if let first = model.shownVersions.first { model.browse(first.id, clearingSearch: true) }
            }.padding(.horizontal, 15).padding(.vertical, 13)

            let versions = model.shownVersions
            if versions.isEmpty {
                VStack(spacing: 10) {
                    if !model.versionSearch.isEmpty {
                        Text("没有匹配的版本").font(.callout).foregroundStyle(Palette.secondary)
                        Button("查找可安装版本…") { model.managePHP(.install, query: model.versionSearch) }
                            .buttonStyle(.link).disabled(model.busy)
                        Button("清除搜索") { model.versionSearch = "" }.buttonStyle(.link)
                    }
                }.frame(maxWidth: .infinity).padding(.top, 20)
                Spacer()
            } else {
                GeometryReader { area in
                    ScrollViewReader { reader in
                        ScrollView(.vertical) {
                            VStack(spacing: 3) {
                                ForEach(versions) { runtime in
                                    VersionRow(model: model, runtime: runtime).id(runtime.id)
                                }
                            }.padding(.horizontal, 10).padding(.bottom, 8)
                        }
                        .id(model.versionSearch)
                        .onChange(of: model.revealVersion) { _, _ in
                            if let id = model.browsingID { reader.scrollTo(id) }
                        }
                        .onChange(of: area.size.height, initial: true) { _, _ in
                            if let id = model.browsingID { reader.scrollTo(id) }
                        }
                        .onChange(of: versions.map(\.id)) { _, ids in
                            if model.versionSearch.isEmpty, let id = model.browsingID { reader.scrollTo(id) }
                            else if let first = ids.first { reader.scrollTo(first, anchor: .top) }
                        }
                    }
                }
            }
            Divider()
            Button {
                if let id = model.data.selected { model.browse(id, clearingSearch: true) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "terminal").font(.system(size: 13, weight: .medium))
                    Text("终端默认").font(.system(size: 12))
                    Spacer(minLength: 3)
                    Text(model.data.selected ?? "跟随 PATH").font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Palette.ink).lineLimit(1).truncationMode(.middle)
                    if model.data.version(model.data.selected) != nil {
                        Image(systemName: "scope").font(.system(size: 13)).foregroundStyle(Palette.tint)
                    }
                }.foregroundStyle(Palette.secondary).padding(.horizontal, 17).frame(height: 48).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help("查看已保存的默认 PHP").disabled(model.data.version(model.data.selected) == nil)
                .accessibilityLabel("定位终端默认版本 " + (model.data.selected ?? "跟随 PATH"))
        }
        .foregroundStyle(Palette.ink)
        .frame(width: 228).frame(maxHeight: .infinity)
        .background(Palette.sidebar)
    }
}

private struct VersionRow: View {
    @ObservedObject var model: Model
    let runtime: Runtime
    @ViewState private var hover = false
    private var active: Bool { model.browsingID == runtime.id }
    private var isDefault: Bool { runtime.id == model.data.selected }

    private var icon: some View {
        Image(systemName: "terminal.fill").font(.system(size: 17, weight: .medium))
            .foregroundStyle(active ? Color.white : Palette.secondary)
            .frame(width: 32, height: 32)
            .background(active ? Palette.action : Palette.card, in: RoundedRectangle(cornerRadius: 9))
            .overlay { if !active { RoundedRectangle(cornerRadius: 9).stroke(Palette.line, lineWidth: 0.8) } }
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text("PHP " + runtime.version).font(.system(size: 14.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(active ? Palette.tint : Palette.ink).lineLimit(1).minimumScaleFactor(0.85)
                Spacer(minLength: 0)
                if isDefault {
                    Text("默认").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.tint)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Palette.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 5))
                }
            }
            HStack(spacing: 2) {
                Text("Swoole " + runtime.swoole).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                    .lineLimit(1).minimumScaleFactor(0.84)
                Spacer(minLength: 0)
                FPMIndicator(status: model.fpmStatus(runtime),
                             action: model.fpmOperation.flatMap { $0.version == runtime.id ? $0.action : nil }, compact: true)
            }
        }
    }

    var body: some View {
        let status = model.fpmStatus(runtime)
        let label = "PHP \(runtime.id)\(isDefault ? " 默认" : "")，Swoole \(runtime.swoole)，FPM \(status.state.rawValue)"
        let background: Color = active ? Palette.highlight : (hover ? Palette.line.opacity(0.5) : .clear)
        return Button { model.browse(runtime.id) } label: {
            HStack(spacing: 10) {
                icon
                information
            }.padding(.horizontal, 11).frame(height: 52)
                .background(background, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hover = $0 }
            .help(label + "\n" + (status.addresses.isEmpty ? status.detail : status.addresses) + "\n" + runtime.php.path)
            .accessibilityLabel(label)
            .accessibilityAddTraits(active ? .isSelected : [])
            .contextMenu {
                Button("查看扩展") { model.browse(runtime.id) }
                if !isDefault {
                    Button("将 PHP " + runtime.id + " 设为默认") { model.setDefault(runtime.id) }.disabled(model.busy)
                }
                Divider()
                VersionActions(model: model, runtime: runtime)
            }
    }
}

struct VersionActions: View {
    @ObservedObject var model: Model
    let runtime: Runtime

    var body: some View {
        FPMMenu(model: model, runtime: runtime)
        Divider()
        BrewVersionActions(model: model, runtime: runtime)
        Divider()
        Button("终端设置…") { model.terminalSetup = true }.disabled(model.busy || model.sheetOpen)
        Button("复制当前终端切换命令") { model.copy(runtime.command, notice: "已复制 PHP \(runtime.version) 切换命令") }
        Button("复制 PHP 路径") { model.copy(runtime.php.path) }
        Divider()
        if let ini = runtime.ini {
            Button("在访达中显示 php.ini") { NSWorkspace.shared.activateFileViewerSelecting([ini]) }
        }
        Button("打开扩展目录") { NSWorkspace.shared.open(runtime.directory) }
            .disabled(!FileManager.default.fileExists(atPath: runtime.directory.path))
        Button("在访达中显示 PHP") { NSWorkspace.shared.activateFileViewerSelecting([runtime.php]) }
        if runtime.id == model.data.selected {
            Divider()
            Button("取消默认版本…") { model.resetPrompt = true }.disabled(model.busy)
        }
    }
}

struct BrewVersionActions: View {
    @ObservedObject var model: Model
    let runtime: Runtime

    var body: some View {
        if model.canManagePHP(runtime) {
            Button("升级 PHP \(runtime.id)…", systemImage: "arrow.up.circle") {
                model.managePHP(.upgrade, runtime: runtime)
            }.disabled(model.busy || model.sheetOpen)
            Button("卸载 PHP \(runtime.id)…", systemImage: "trash", role: .destructive) {
                model.managePHP(.remove, runtime: runtime)
            }.disabled(model.busy || model.sheetOpen)
        } else {
            Button("Homebrew 无法管理此版本") {}.disabled(true)
        }
    }
}
