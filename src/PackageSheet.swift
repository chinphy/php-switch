import SwiftUI
import AppKit

struct PackageSheet: View {
    @ObservedObject var model: Model
    @StateObject private var session: PackageSession
    @Environment(\.dismiss) private var dismiss
    let route: PackageRoute

    init(model: Model, route: PackageRoute) {
        self.model = model
        self.route = route
        _session = StateObject(wrappedValue: PackageSession(route: route))
    }

    private var installing: Bool { route.action == .install }
    private var showCatalog: Bool { installing || (route.action == .upgrade && session.method == .pie) }
    private var removing: Bool { route.action == .remove }
    private var title: String {
        switch route.action {
        case .install: return "安装扩展"
        case .upgrade: return "升级或更换版本"
        case .remove: return "卸载扩展"
        }
    }
    private var target: Runtime? { model.data.versions.first { $0.id == session.runtimeID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(.system(size: 21, weight: .bold)).foregroundStyle(Palette.ink)
                Spacer()
                if !removing && session.phase == .choosing {
                    Picker("安装方式", selection: Binding(get: { session.method }, set: { session.changeSource($0) })) {
                        ForEach(PackageSource.allCases, id: \.self) { method in Text(method.rawValue).tag(method) }
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 144)
                        .accessibilityLabel("安装方式").help("选择 PECL 源码或 PIE 包")
                        .padding(.trailing, 8)
                }
                Text("PHP " + session.runtimeID).font(.system(size: 13, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 11).padding(.vertical, 6).foregroundStyle(Palette.tint)
                    .background(Palette.tint.opacity(0.1), in: Capsule())
            }.padding(.horizontal, 23).frame(height: 65)
            Divider()
            if let target, let item = session.request(target) {
                if session.phase == .choosing {
                    HStack(alignment: .top, spacing: 19) {
                        if showCatalog {
                            PackagePicker(session: session, target: target)
                            Divider()
                        }
                        if !session.matchesSearch {
                            let other: PackageSource = session.method == .pecl ? .pie : .pecl
                            VStack(spacing: 14) {
                                Image(systemName: "magnifyingglass").font(.title).foregroundStyle(Palette.muted)
                                Text(session.choices.isEmpty ? "未找到匹配的扩展" : "请选择对应的扩展包")
                                    .font(.headline)
                                Button("在 " + other.rawValue + " 中查找") { session.changeSource(other) }
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else if removing { removalPanel(item) } else { options(item) }
                    }.padding(21)
                } else {
                    outcome(item).padding(24)
                }
                Divider()
                footer(item).padding(.horizontal, 23).frame(height: 62)
            } else {
                Text("所选环境已变化，请刷新后重试。").padding()
                Spacer()
                Button("关闭") { dismiss() }.padding()
            }
        }
        .frame(width: showCatalog ? 764 : 555, height: removing ? 390 : 510)
        .background(Palette.background).tint(Palette.tint)
        .interactiveDismissDisabled(session.phase == .running)
        .task(id: session.name) { await session.loadVersions(session.name) }
        .onChange(of: session.package?.id, initial: true) { _, _ in
            if let target { session.enable = session.request(target)?.conflict == nil }
        }
    }

    private func identity(_ item: PackageRequest) -> some View {
        HStack(spacing: 12) {
            ModuleIcon(id: item.package.id).scaleEffect(1.38).frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.package.label).font(.system(size: 18, weight: .semibold, design: .rounded)).lineLimit(1)
                Text(removing ? "本机扩展" : item.package.source).font(.system(size: 11.5)).foregroundStyle(Palette.secondary)
                    .lineLimit(1).truncationMode(.middle).help(removing ? item.destination.path : item.package.source)
            }
            Spacer()
            if let current = item.current {
                Text(current.version.map { "当前 " + $0 } ?? "已安装 · 未启用")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.secondary)
            }
        }
    }

    private func options(_ item: PackageRequest) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            identity(item)
            ReleasePicker(session: session)
            if item.action == .install {
                Toggle("安装后启用", isOn: $session.enable).toggleStyle(.checkbox)
            } else {
                Label(item.activeAfter ? "更新后继续启用" : "更新后保持未启用", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(Palette.secondary)
            }
            if !session.fetching, let info = session.instruction(for: item) {
                Label(info, systemImage: "info.circle").foregroundStyle(Palette.secondary)
                    .font(.callout).lineLimit(3).textSelection(.enabled)
            } else if let conflict = item.conflict, !item.activeAfter {
                Label("已启用 \(conflict)。可先安装，关闭 \(conflict) 后再启用此扩展。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(Palette.secondary)
            } else if let selected = session.selected, !selected.stable {
                Label("所选版本为预发布版。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else {
                Text("可从列表选择版本，也可以直接输入版本号。留空使用最新稳定版。")
                    .foregroundStyle(Palette.secondary).font(.callout)
            }
            Spacer(minLength: 0)
            VStack(alignment: .leading, spacing: 8) {
                Label("PHP " + item.runtime.version + " 的扩展目录", systemImage: "folder")
                    .font(.system(size: 12, weight: .medium))
                Text(item.runtime.directory.path).font(.system(size: 11.5, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Text(session.method == .pie
                     ? "使用本机 PIE 下载和构建可信扩展，由应用验证并安装，不改动全局 PIE 记录。"
                     : "使用 phpize 编译可信的 PECL 源码。应用管理 .so 和加载配置，不改动外部安装记录。")
                    .font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(Palette.secondary).padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 11))
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func removalPanel(_ item: PackageRequest) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            identity(item)
            Text("确定从 PHP \(item.runtime.version) 卸载 \(item.package.label) 吗？").font(.headline)
            Text("将删除下面的扩展文件及其加载行。其他扩展设置和 PECL、PIE 安装记录会保留。若只想临时停用，请取消并关闭开关。")
                .font(.callout).lineSpacing(3).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            Text(item.destination.path).font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            if let issue = session.instruction(for: item) { Text(issue).font(.caption).foregroundStyle(.orange) }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func outcome(_ item: PackageRequest) -> some View {
        VStack(spacing: 14) {
            switch session.phase {
            case .running:
                ProgressView().controlSize(.regular)
                Text(session.stopping ? "正在取消…" : session.step.rawValue).font(.headline)
                Text(session.line).foregroundStyle(Palette.secondary).textSelection(.enabled)
                if let version = item.release?.version {
                    Text(item.package.label + " " + version).font(.system(.body, design: .monospaced))
                }
            case .complete:
                Image(systemName: "checkmark.circle.fill").font(.system(size: 39)).foregroundStyle(Palette.green)
                Text(session.message).font(.headline).multilineTextAlignment(.center)
                Text("新启动的 PHP 进程会读取更新，已运行的服务需自行重启。")
                    .font(.callout).foregroundStyle(Palette.secondary)
            case .failed:
                HStack {
                    Label("操作未完成", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.headline)
                    Spacer()
                    Button("复制错误信息") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(session.message, forType: .string)
                    }
                }
                ScrollView {
                    Text(session.message).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }.background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            case .choosing: EmptyView()
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func buttonLabel(_ item: PackageRequest) -> String {
        if item.action == .remove { return "确认卸载" }
        guard session.matchesSearch, let version = item.release?.version else { return item.action.rawValue }
        if item.action == .install { return "安装 " + version }
        if let old = item.current?.version {
            if PackageRelease.matches(old, version) { return "已安装" }
            if old.compare(version, options: .numeric) == .orderedDescending { return "降级到 " + version }
        }
        return (item.current?.version == nil ? "更换为 " : "升级到 ") + version
    }

    private func footer(_ item: PackageRequest) -> some View {
        HStack(spacing: 12) {
            if session.phase == .choosing {
                if session.message.isEmpty {
                    Text("仅影响 PHP " + session.runtimeID).foregroundStyle(Palette.secondary).font(.callout)
                } else {
                    Text(session.message).foregroundStyle(Palette.secondary).font(.callout)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                let blocked = model.busy || session.instruction(for: item) != nil
                Button(role: removing ? .destructive : nil) { session.submit(item, model: model) } label: {
                    Text(buttonLabel(item)).fontWeight(.semibold).foregroundStyle(.white)
                        .lineLimit(1).padding(.horizontal, 15).frame(height: 29)
                        .background(removing ? Color(red: 0.78, green: 0.16, blue: 0.18) : Palette.action,
                                    in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).disabled(blocked).opacity(blocked ? 0.5 : 1)
            } else if session.phase == .running {
                Text(session.step == .commit ? "正在应用更改，请稍候。" : "完成验证后才会应用更改。")
                    .foregroundStyle(Palette.secondary).font(.callout)
                Spacer()
                Button("取消操作") { session.cancel() }.disabled(session.step == .commit || session.stopping)
            } else {
                Spacer()
                if session.phase == .failed {
                    Button("返回") { session.message = ""; session.phase = .choosing }
                }
                Button(session.phase == .complete ? "完成" : "关闭") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
