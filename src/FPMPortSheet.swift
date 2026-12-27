import AppKit
import SwiftUI

@MainActor
final class FPMPortSession: ObservableObject, Identifiable {
    let target: FPMTarget
    let manager: @Sendable () -> FPMManager
    @Published private(set) var plan: FPMPortPlan?
    @Published private(set) var loading = false
    @Published private(set) var entry: FPMPortEntry?
    @Published private(set) var suggested: Int?
    @Published var input = "" {
        didSet { if input != oldValue { problem = "" } }
    }
    @Published var startAfterSaving = false
    @Published var saving = false
    @Published var problem = ""
    private var locks = [String: String]()

    init(target: FPMTarget, manager: @escaping @Sendable () -> FPMManager) {
        self.target = target
        self.manager = manager
    }

    var port: Int? { FPMEndpoint.number(input) }
    var running: Bool { plan?.expected.running == true }
    var button: String { running ? "保存并重启" : (startAfterSaving ? "保存并启动" : "保存") }
    var locked: String? { entry.flatMap { locks[$0.pool] } }
    var canSave: Bool {
        guard let port, let entry else { return false }
        return !loading && !saving && locked == nil && port != entry.endpoint.port
    }

    func load() {
        guard !loading, !saving else { return }
        loading = true
        problem = ""
        startAfterSaving = false
        let target = target, provider = manager
        Task {
            defer { loading = false }
            do {
                let (result, locks) = try await Task.detached(priority: .userInitiated) {
                    let manager = provider()
                    guard let status = manager.snapshot()[target.version], status.target == target else {
                        throw LocalError("所选 PHP 的服务已变化，请关闭窗口并刷新版本列表。")
                    }
                    let plan = try FPMPortPlan(status, manager: manager)
                    var issues = [String: String]()
                    for item in plan.entries {
                        do { try item.verifyIndependent(target, among: manager.targets) }
                        catch { issues[item.pool] = error.localizedDescription }
                    }
                    return (plan, issues)
                }.value
                plan = result
                self.locks = locks
                if let first = result.entries.first { select(first) }
            } catch {
                plan = nil
                entry = nil
                problem = error.localizedDescription
            }
        }
    }

    func select(_ selected: FPMPortEntry) {
        guard !saving, let plan, plan.entries.contains(selected) else { return }
        entry = selected
        input = selected.endpoint.digits
        problem = ""
        suggested = nil
        guard locked == nil else { return }
        Task {
            let number = await Task.detached(priority: .utility) { plan.suggestion(for: selected) }.value
            if entry == selected { suggested = number }
        }
    }
}

struct FPMPortSheet: View {
    @ObservedObject var model: Model
    @ObservedObject var session: FPMPortSession
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("修改 PHP-FPM 端口").font(.system(size: 20, weight: .bold))
                Spacer()
                Text("PHP " + session.target.version)
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 11).frame(height: 27).foregroundStyle(Palette.tint)
                    .background(Palette.tint.opacity(0.1), in: Capsule())
            }.padding(.horizontal, 23).frame(height: 63)
            Divider()
            if session.loading {
                ProgressView("正在读取进程池配置…").frame(maxWidth: .infinity, minHeight: 244)
            } else if let plan = session.plan, let item = session.entry {
                VStack(alignment: .leading, spacing: 16) {
                    editor(plan, item: item)
                    if session.running {
                        Label("保存会重启此版本的 PHP-FPM，可能中断正在处理的请求。", systemImage: "arrow.clockwise")
                            .font(.system(size: 12.5))
                    } else {
                        Toggle("保存后启动此版本的 PHP-FPM", isOn: $session.startAfterSaving)
                            .toggleStyle(.checkbox).disabled(session.locked != nil)
                    }
                    Text("如果使用 Nginx 或 Apache，请同步更新该站点的 FastCGI 地址。")
                        .font(.system(size: 12)).foregroundStyle(Palette.secondary)
                }
                .padding(.horizontal, 23).padding(.vertical, 20)
                .disabled(session.saving)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    problem
                    Text("可在访达中查看 PHP-FPM 配置文件。").foregroundStyle(Palette.secondary)
                }.padding(23).frame(maxWidth: .infinity, minHeight: 156, alignment: .leading)
            }
            Divider()
            footer
        }
        .frame(width: 512)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(Palette.ink).background(Palette.background).tint(Palette.tint)
        .interactiveDismissDisabled(session.saving)
        .onAppear { session.load() }
    }

    private func editor(_ plan: FPMPortPlan, item: FPMPortEntry) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("进程池").foregroundStyle(Palette.secondary)
                if plan.entries.count > 1 {
                    Picker("选择进程池", selection: Binding(get: { item.pool }, set: { selected in
                        if let next = plan.entries.first(where: { $0.pool == selected }) { session.select(next) }
                    })) {
                        ForEach(plan.entries) { entry in Text(entry.pool).tag(entry.pool) }
                    }.labelsHidden().frame(maxWidth: 128)
                } else {
                    Text(item.pool).fontWeight(.semibold).lineLimit(1)
                }
                Spacer(minLength: 5)
                Text(item.endpoint.address).font(.system(size: 12, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).help(item.endpoint.address)
                FPMIndicator(status: plan.expected, action: nil)
            }
            Divider()
            HStack(spacing: 10) {
                Text("新端口").fontWeight(.medium)
                HStack(spacing: 0) {
                    if !item.endpoint.prefix.isEmpty {
                        Text(item.endpoint.prefix).foregroundStyle(Palette.secondary)
                            .lineLimit(1).truncationMode(.middle).help(item.endpoint.prefix)
                    }
                    TextField("1–65535", text: $session.input)
                        .textFieldStyle(.plain).focused($focused).accessibilityLabel("新监听端口")
                        .frame(width: 78).disabled(session.locked != nil)
                }
                .font(.system(size: 14, design: .monospaced))
                .padding(.horizontal, 11).frame(width: 212, height: 34, alignment: .leading)
                .background(Palette.subtle, in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).stroke(focused ? Palette.tint : Palette.line) }
                .contentShape(Rectangle()).onTapGesture { focused = true }
                Spacer(minLength: 0)
                if let suggested = session.suggested {
                    Button {
                        session.input = String(suggested)
                    } label: {
                        Label("使用 " + String(suggested), systemImage: "wand.and.stars")
                            .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.tint)
                            .fixedSize().padding(.horizontal, 10).frame(height: 30)
                            .background(Palette.selected, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("使用已检测的空闲端口，保存前还会再次检查")
                }
            }
            if session.problem.isEmpty {
                hint(plan, item: item)
                    .font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            } else {
                problem
            }
        }
        .padding(15).background(Palette.card, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).stroke(Palette.line) }
    }

    @ViewBuilder private func hint(_ plan: FPMPortPlan, item: FPMPortEntry) -> some View {
        if let locked = session.locked {
            Label(locked, systemImage: "lock").foregroundStyle(Palette.secondary)
        } else if let number = session.port, let address = FPMEndpoint(item.endpoint.address(number)) {
            if let other = plan.otherVersion(using: address) {
                Label("PHP \(other) 也配置了这个地址。同时运行时请使用不同端口。", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(Palette.adaptive(0xA15108, 0xFFB477))
            } else if number == item.endpoint.port {
                Text("仅修改端口，保留原监听地址。可输入 1 到 65535。").foregroundStyle(Palette.secondary)
            } else {
                Label("将监听 " + address.address + "，保存前会检查端口占用。", systemImage: "arrow.right.circle")
                    .foregroundStyle(Palette.secondary)
            }
        } else {
            Label("请输入 1 到 65535 之间的整数。", systemImage: "exclamationmark.circle").foregroundStyle(.red)
        }
    }

    private var problem: some View {
        let text = Text(session.problem).font(.system(size: 12.5))
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
            if session.problem.count < 96 {
                text.fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView { text }.frame(height: 78)
            }
        }.foregroundStyle(Palette.adaptive(0xB9313A, 0xFF8F94))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if session.saving {
                ProgressView().controlSize(.small)
                Text(session.running ? "正在保存并验证重启…" : "正在保存并验证…").font(.callout)
            } else {
                let file = session.entry?.file ?? session.target.config
                Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                    Label(file.lastPathComponent, systemImage: "doc.text")
                        .font(.callout).foregroundStyle(Palette.secondary).lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help("在访达中显示 " + file.path)
                Button { session.load() } label: {
                    Image(systemName: "arrow.clockwise").foregroundStyle(Palette.secondary)
                }.buttonStyle(.plain).help("重新读取配置和服务状态").disabled(session.loading)
                    .accessibilityLabel("重新读取配置和服务状态")
            }
            Spacer(minLength: 0)
            Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(session.saving)
            Button(session.button) { model.savePort(session) }
                .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                .disabled(!session.canSave || model.busy)
        }.controlSize(.large).padding(.horizontal, 23).frame(height: 63)
    }
}
