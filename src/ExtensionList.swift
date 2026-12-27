import SwiftUI

struct ModuleIcon: View {
    let id: String
    private var style: (String, Color) {
        switch id {
        case "swoole": return ("bolt.fill", Palette.tint)
        case "redis": return ("square.3.layers.3d", .red)
        case "xdebug": return ("ladybug.fill", .orange)
        case "apcu", "memcached": return ("memorychip", .teal)
        case "mongodb": return ("leaf.fill", Palette.green)
        case "swow": return ("waveform.path.ecg", .blue)
        case "zend opcache": return ("speedometer", .orange)
        case "openssl", "sodium", "hash": return ("lock.shield.fill", Palette.green)
        case "curl", "sockets", "ftp", "soap": return ("globe", .blue)
        case "intl", "mbstring", "iconv", "gettext": return ("character.bubble", .indigo)
        case "zip", "zlib", "bz2", "phar": return ("archivebox.fill", .orange)
        case "gd", "exif", "imagick": return ("photo.fill", .pink)
        default:
            if id.contains("sql") || id.contains("pdo") || id.contains("odbc") {
                return ("cylinder.split.1x2.fill", .teal)
            }
            return ("puzzlepiece.extension.fill", Palette.secondary)
        }
    }
    var body: some View {
        Image(systemName: style.0).font(.system(size: 13, weight: .semibold)).foregroundStyle(style.1)
            .frame(width: 26, height: 26).background(style.1.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
    }
}

struct ExtensionList: View {
    @ObservedObject var model: Model
    let runtime: Runtime

    var body: some View {
        let rows = model.filtered
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("扩展管理").font(.system(size: 18, weight: .bold)).foregroundStyle(Palette.ink)
                Text(String(runtime.modules.count)).font(.system(size: 12, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 8).frame(height: 21).foregroundStyle(Palette.secondary)
                    .background(Palette.line.opacity(0.66), in: Capsule())
                Spacer()
                Button { model.installPackage() } label: {
                    Label("安装扩展", systemImage: "plus").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white).padding(.horizontal, 13).frame(height: 31)
                        .background(Palette.action, in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).disabled(model.busy)
                    .help("为 PHP " + runtime.id + " 安装扩展（⇧⌘I）")
                    .accessibilityLabel("为 PHP " + runtime.id + " 安装扩展")
            }
            HStack(spacing: 12) {
                HStack(spacing: 2) {
                    ForEach(Scope.allCases, id: \.self) { scope in
                        let selected = scope == model.filter
                        Button { model.filter = scope } label: {
                            Text(scope.rawValue).font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                .frame(width: 64, height: 25)
                                .foregroundStyle(selected ? Palette.tint : Palette.secondary)
                                .background(selected ? Palette.card : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                            .help(scope == .editable ? "只显示可启用或禁用的扩展" : scope.rawValue)
                    }
                }.padding(3).background(Palette.sidebar, in: RoundedRectangle(cornerRadius: 9))
                    .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.line, lineWidth: 0.7) }
                Spacer(minLength: 0)
                SearchField(prompt: "搜索扩展或版本", text: $model.search, shortcut: "⌘F", request: model.findRequest)
                    .frame(maxWidth: 224)
            }.padding(.vertical, 14)

            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text("扩展名称").frame(maxWidth: .infinity, alignment: .leading)
                    Text("版本").frame(width: 124, alignment: .leading)
                    Text("状态").frame(width: 100, alignment: .leading)
                    Text("操作").frame(width: 91)
                }.padding(.horizontal, 16).frame(height: 35)
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
                    .background(Palette.subtle)
                Rectangle().fill(Palette.line).frame(height: 1)
                if rows.isEmpty {
                    empty
                } else {
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { module in
                                ModuleRow(model: model, runtime: runtime, module: module)
                            }
                        }
                    }.id(runtime.id + "/" + model.filter.rawValue + "/" + model.search)
                }
            }
            .background(Palette.card).clipShape(RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).stroke(Palette.line, lineWidth: 1) }
            HStack(spacing: 7) {
                if model.notice.isEmpty {
                    if !model.search.isEmpty || model.filter != .all {
                        Text("显示 \(rows.count) 项")
                        if !rows.isEmpty { Button("清除筛选") { model.clearFilters() }.buttonStyle(.link) }
                    } else {
                        Circle().fill(Palette.green).frame(width: 7, height: 7)
                        Text("已启用 \(runtime.enabled)")
                        Circle().stroke(Palette.muted, lineWidth: 1.3).frame(width: 7, height: 7).padding(.leading, 10)
                        Text("未启用 \(runtime.modules.count - runtime.enabled)")
                    }
                    Spacer()
                    if !rows.isEmpty { Text("点按扩展查看详情").foregroundStyle(Palette.secondary) }
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.green)
                    Text(model.notice).lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.ink)
                    Spacer(minLength: 0)
                }
            }.foregroundStyle(Palette.secondary).font(.system(size: 11.5)).frame(height: 47)
        }.padding(.top, 18).padding(.horizontal, 23)
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.system(size: 24)).foregroundStyle(Palette.muted)
            Text(model.search.isEmpty && model.filter == .disabled ?
                 "PHP \(runtime.id) 没有未启用的扩展" : "PHP \(runtime.id) 中没有符合条件的扩展")
                .font(.callout).foregroundStyle(Palette.secondary)
            HStack(spacing: 10) {
                Button("清除筛选") { model.clearFilters() }
                if let package = ExtensionPackage(model.search), runtime.modules[package.id] == nil {
                    Button("查找并安装…") { model.installPackage(name: package.id) }.disabled(model.busy)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ModuleRow: View {
    @ObservedObject var model: Model
    let runtime: Runtime
    let module: Module
    @ViewState private var hovered = false
    private var status: String { module.builtIn ? "内置" : (module.loaded ? "已启用" : "未启用") }
    private var canEdit: Bool { module.edit != nil }

    private func showDetail() {
        guard model.browsingID == runtime.id else { return }
        model.detail = Detail(id: module.id, title: module.display, version: runtime.id)
    }

    private var titleCell: some View {
        HStack(spacing: 10) {
            ModuleIcon(id: module.id)
            Text(module.display).lineLimit(1).font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Palette.ink)
            if hovered {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.tint)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var versionCell: some View {
        Text(module.version ?? "—").lineLimit(1).truncationMode(.middle)
            .font(.system(size: 12.5, design: .monospaced))
            .foregroundStyle(module.loaded ? Palette.ink : Palette.muted)
            .frame(width: 124, alignment: .leading)
    }

    private var statusCell: some View {
        HStack(spacing: 7) {
            if module.builtIn {
                Image(systemName: "cpu").font(.system(size: 11)).foregroundStyle(Palette.secondary)
            } else if module.loaded {
                Circle().fill(Palette.green).frame(width: 7, height: 7)
            } else {
                Circle().stroke(Palette.muted, lineWidth: 1.4).frame(width: 7, height: 7)
            }
            Text(status).font(.system(size: 12.5))
                .foregroundStyle(module.loaded && !module.builtIn ? Palette.green : Palette.secondary)
        }.frame(width: 100, alignment: .leading)
    }

    private var controls: some View {
        HStack(spacing: 10) {
            if canEdit {
                ExtensionSwitch(model: model, runtime: runtime, module: module)
                    .frame(width: 45)
            } else if !module.builtIn {
                Image(systemName: "lock.fill").foregroundStyle(Palette.muted).frame(width: 45)
                    .help(module.locked ?? "只读")
            } else {
                Button("详情") { showDetail() }.buttonStyle(.plain).foregroundStyle(Palette.secondary)
                    .font(.system(size: 12)).frame(width: 45)
            }
            Menu { actions } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.secondary).frame(width: 25, height: 29).contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(model.busy)
                .accessibilityLabel("管理 PHP " + runtime.id + " 的 " + module.display)
                .help("查看 " + module.display + " 的可用操作")
        }.frame(width: 91)
    }

    private var detailButton: some View {
        let label = "\(module.display) \(module.version ?? "")，\(status)，查看详情"
        let tooltip: String = module.locked ?? module.version ?? module.file?.path ?? module.name
        return Button(action: showDetail) {
            HStack(spacing: 0) {
                titleCell
                versionCell
                statusCell
            }.frame(height: 43).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(tooltip)
    }

    var body: some View {
        HStack(spacing: 0) {
            detailButton
            controls
        }.padding(.horizontal, 16)
            .background(hovered ? Palette.tint.opacity(0.055) : Palette.card)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.line.opacity(0.7)).frame(height: 0.7) }
            .onHover { hovered = $0 }
            .contextMenu { actions }
    }

    @ViewBuilder private var actions: some View {
        Button("查看详情") { showDetail() }
        Button("复制扩展名") { model.copy(module.name) }
        if let file = module.file {
            Button("在访达中显示扩展文件") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
        if PackageRequest.restriction(module, in: runtime) == nil {
            Divider()
            Button("升级或更换版本…") {
                model.packageRoute = PackageRoute(.upgrade, runtime: runtime, name: module.id)
            }.disabled(model.busy)
            Button("卸载扩展…") {
                model.packageRoute = PackageRoute(.remove, runtime: runtime, name: module.id)
            }.disabled(model.busy)
        }
    }
}
