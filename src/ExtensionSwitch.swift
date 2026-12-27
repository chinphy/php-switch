import SwiftUI

struct ExtensionSwitch: View {
    @ObservedObject var model: Model
    let runtime: Runtime
    let module: Module
    var showLabel = false
    private var action: String { module.loaded ? "禁用" : "启用" }
    private var label: String { action + " PHP " + runtime.version + " 的 " + module.display }
    var body: some View {
        if model.updating == runtime.id + "/" + module.id {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small).frame(width: 32)
                if showLabel { Text("验证中…").font(.callout) }
            }.accessibilityLabel("正在" + label)
        } else if let edit = module.edit {
            let state = Binding(get: { module.loaded }, set: { model.toggle(module, in: runtime, to: $0) })
            HStack(spacing: 7) {
                if showLabel { Text(module.loaded ? "已启用" : "未启用").font(.callout).foregroundStyle(Palette.secondary) }
                Toggle(label, isOn: state).toggleStyle(.switch).labelsHidden()
                    .controlSize(.small).tint(Palette.action).disabled(model.busy)
                    .accessibilityLabel(label)
                    .help(label + "\n" + edit.file.path)
            }
        } else if let reason = module.locked {
            if showLabel || !module.builtIn {
                Label(showLabel ? reason : "", systemImage: "lock.fill")
                    .font(.system(size: 12)).foregroundStyle(Palette.secondary).help(reason)
            } else {
                Text("内置").font(.system(size: 11)).foregroundStyle(Palette.secondary).help("此扩展已编译进 PHP，无法单独关闭。")
            }
        }
    }
}

extension View {
    func extensionErrorAlert(_ model: Model, detail: Bool) -> some View {
        let presented = Binding(get: { model.extensionError != nil && (model.detail != nil) == detail },
                                set: { if !$0 { model.extensionError = nil } })
        return alert("扩展状态未能更新", isPresented: presented) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(model.extensionError ?? "")
        }
    }
}
