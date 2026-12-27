import SwiftUI
import AppKit

struct ModuleDetail: View {
    @ObservedObject var model: Model
    let detail: Detail
    @ViewState private var package: PackageRoute?
    @ViewState private var text = ""
    @ViewState private var loading = false
    @ViewState private var copied = false
    @Environment(\.dismiss) private var dismiss
    private var runtime: Runtime? { model.data.version(detail.version) }
    private var module: Module? { runtime?.modules[detail.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(detail.title).font(.system(size: 22, weight: .bold, design: .rounded))
                if let number = module?.version {
                    Text(number).font(.system(.body, design: .monospaced)).foregroundStyle(Palette.tint)
                }
                Spacer()
                if let runtime, let module {
                    ExtensionSwitch(model: model, runtime: runtime, module: module, showLabel: true)
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).disabled(model.updating != nil)
            }
            HStack(spacing: 9) {
                Label("PHP " + detail.version, systemImage: "terminal")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.tint).fixedSize()
                if let path = module?.file?.path ?? runtime?.php.path {
                    Text(path).font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.secondary)
                        .textSelection(.enabled).help(path)
                }
            }.frame(height: 24)
            if module?.loaded == true {
                HStack {
                    Text("扩展信息").font(.headline)
                    Spacer()
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                    } label: {
                        Label(copied ? "已复制" : "复制详情", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }.disabled(text.isEmpty)
                }
                ScrollView([.horizontal, .vertical]) {
                    Text(text).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                        .fixedSize().padding(15)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
                .overlay { if loading { ProgressView().controlSize(.small) } }
            } else {
                VStack(spacing: 13) {
                    Image(systemName: "puzzlepiece.extension").font(.system(size: 36)).foregroundStyle(Palette.muted)
                    if let file = module?.file {
                        Text("扩展文件已存在，当前 PHP 未加载它。").font(.headline)
                        Text(file.path).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    } else {
                        Text("此版本未加载该扩展，扩展目录中也没有找到同名文件。")
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let runtime {
                HStack(spacing: 10) {
                    Text(module?.builtIn == true ? "随 PHP 提供" : (module == nil ? "未安装" : "动态扩展")).font(.callout).foregroundStyle(Palette.secondary)
                    Spacer()
                    if let module, PackageRequest.restriction(module, in: runtime) == nil {
                        Button("升级或更换版本…") { package = PackageRoute(.upgrade, runtime: runtime, name: module.id) }
                        Button("卸载…") { package = PackageRoute(.remove, runtime: runtime, name: module.id) }
                    } else if module == nil && ExtensionPackage(detail.id) != nil {
                        Button("安装扩展…") { package = PackageRoute(.install, runtime: runtime, name: detail.id) }
                    } else if let module {
                        Text(PackageRequest.restriction(module, in: runtime) ?? "内置扩展").font(.caption)
                            .foregroundStyle(Palette.secondary).lineLimit(1)
                    }
                }.disabled(model.busy)
            }
            if let ini = module?.edit?.file ?? runtime?.ini {
                HStack {
                    Image(systemName: "doc.text")
                    Text(ini.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    if FileManager.default.fileExists(atPath: ini.path) {
                        Button("定位配置") { NSWorkspace.shared.activateFileViewerSelecting([ini]) }
                    } else {
                        Text("启用时创建")
                    }
                }.font(.system(size: 12)).foregroundStyle(Palette.secondary)
            }
        }
        .padding(24).frame(width: 670, height: 510).background(Palette.background)
        .sheet(item: $package) { route in PackageSheet(model: model, route: route) }
        .extensionErrorAlert(model, detail: true)
        .interactiveDismissDisabled(model.updating != nil)
        .task(id: detail.version + "/" + (module?.version ?? "")) {
            text = ""
            copied = false
            loading = false
            guard let target = runtime, let m = module, m.loaded else { return }
            loading = true
            let backend = model.backend
            let result = await Task.detached(priority: .userInitiated) {
                do { return try backend.info(target, module: m) }
                catch { return error.localizedDescription }
            }.value
            if !Task.isCancelled {
                text = result
                loading = false
            }
        }
    }
}
