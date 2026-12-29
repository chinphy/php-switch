import SwiftUI

struct BrewSheet: View {
    @ObservedObject var model: Model
    @ObservedObject var session: BrewSession
    @Environment(\.dismiss) private var dismiss
    private var action: BrewAction { session.action }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer.padding(.horizontal, 23).frame(height: 62)
        }
        .frame(width: action == .install ? 764 : 610, height: 508)
        .background(Palette.background).foregroundStyle(Palette.ink).tint(Palette.tint)
        .interactiveDismissDisabled(session.locked)
        .onAppear { session.load() }
        .onDisappear { session.cancelQuery() }
        .alert("信任这个第三方配方？", isPresented: $session.confirmingTrust) {
            Button("取消", role: .cancel) {}
            Button("信任并检查") { session.check(trust: true) }
        } message: {
            Text("Homebrew 将保存对 \(session.selected?.id ?? "") 的信任，允许其配方代码在本机运行。仅授权这个配方。检查后仍需确认\(action.rawValue)。")
        }
        .alert("卸载 PHP \(session.current?.version ?? "")？", isPresented: $session.confirmingRemoval) {
            Button("取消", role: .cancel) {}
            Button("确认卸载", role: .destructive) { session.submit(model: model, confirmedRemoval: true) }
        } message: {
            Text(removalMessage)
        }
    }

    private var removalMessage: String {
        var text = "将通过 Homebrew 卸载 \(session.current?.formula.id ?? "")。使用这个版本的项目和脚本可能无法运行。"
        if session.plan?.needsReplacement == true {
            if let target = session.replacement.target { text += "默认版本将更新为 PHP \(target)。" }
            else { text += "将取消终端默认设置。" }
        }
        return text
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text(action.rawValue + " PHP").font(.system(size: 20, weight: .bold))
            Text("Homebrew").font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.tint).padding(.horizontal, 9).frame(height: 23)
                .background(Palette.tint.opacity(0.09), in: Capsule())
            Spacer()
            if session.phase == .choosing {
                if session.sources.count > 1 {
                    Picker("安装来源", selection: $session.source) {
                        ForEach(session.sources, id: \.self) { source in Text(source.title).tag(source) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        .onChange(of: session.source) { _, _ in session.match(keepingBranch: true) }
                }
                Button { session.load() } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Palette.secondary).frame(width: 26, height: 28)
                }.buttonStyle(.plain).help("重新读取 Homebrew 配方").accessibilityLabel("刷新 PHP 配方")
            }
        }.padding(.horizontal, 23).frame(height: 65)
    }

    @ViewBuilder private var content: some View {
        switch session.phase {
        case .loading, .checking:
            VStack(spacing: 14) {
                ProgressView().controlSize(.regular)
                Text(session.phase == .loading && action == .install ? "正在获取 Homebrew 可用版本…" : "正在检查 PHP 和依赖项…")
                Text(session.authorizing ? "正在信任所选配方，检查结束后仍需确认操作。" : "检查期间不会安装、升级或卸载 PHP。")
                    .font(.callout).foregroundStyle(Palette.secondary)
            }
        case .choosing: BrewPicker(session: session).padding(20)
        case .trust:
            if let entry = session.selected, let old = session.current {
                VStack(alignment: .leading, spacing: 19) {
                    identity("PHP " + old.version, key: entry.formula.id)
                    Text("检查升级需要信任此配方").font(.headline)
                    Text("这一版本由 \(entry.formula.source.rawValue) 安装。Homebrew 需要你的授权才能读取第三方配方并检查可升级版本。")
                        .foregroundStyle(Palette.secondary).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    console("brew trust --formula " + entry.id, output: "")
                        .frame(height: 51)
                    Text("授权仅针对这一项，后续仍需确认升级。").foregroundStyle(Palette.secondary).font(.callout)
                    Spacer(minLength: 0)
                }.padding(25)
            }
        case .review:
            if let plan = session.plan { review(plan) }
        case .running:
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("正在\(action.rawValue) PHP \(session.plan?.request.version ?? "")").font(.headline)
                }
                console(session.plan?.request.command ?? "", output: session.progress, follow: true)
            }.padding(24)
        case .failed:
            VStack(alignment: .leading, spacing: 16) {
                Label("未能完成\(action.rawValue)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.headline)
                console(session.plan?.request.command ?? "", output: session.message)
            }.padding(24)
        case .current, .complete:
            VStack(spacing: 15) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 42)).foregroundStyle(Palette.green)
                Text(session.phase == .current ? "当前版本无需升级" : "PHP \(session.plan?.request.version ?? "") 已\(action.rawValue)")
                    .font(.title2.bold())
                Text(completionText).multilineTextAlignment(.center).lineSpacing(4).foregroundStyle(Palette.secondary)
                    .textSelection(.enabled).frame(maxWidth: 455)
            }.padding(25)
        }
    }

    private var completionText: String {
        if !session.message.isEmpty { return session.message }
        let detail = model.data.selected.map { "已保存的默认版本为 PHP \($0)。" } ?? "新终端将按照 PATH 查找 PHP。"
        if action == .install { return "已选中新版本，可继续管理扩展。" + detail }
        if action == .upgrade { return detail + " 如有常驻 PHP 服务，请按需重启。" }
        return detail
    }

    private func identity(_ title: String, key: String) -> some View {
        HStack(spacing: 13) {
            Image(systemName: action == .remove ? "trash" : action == .upgrade ? "arrow.up.circle" : "terminal")
                .font(.system(size: 21, weight: .medium)).foregroundStyle(action == .remove ? Color.red : Palette.tint)
                .frame(width: 46, height: 46)
                .background((action == .remove ? Color.red : Palette.tint).opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 20, weight: .bold, design: .rounded))
                Text(key).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).foregroundStyle(Palette.secondary)
            }
            Spacer()
        }
    }

    private func review(_ plan: BrewPlan) -> some View {
        let request = plan.request
        let from = request.current?.keg ?? ""
        let to = request.item.release?.keg ?? ""
        let title = action == .upgrade ? from + " → " + to : request.version
        return VStack(alignment: .leading, spacing: 14) {
            identity("PHP " + title, key: request.formula.id)
            if plan.needsReplacement {
                HStack {
                    Label("卸载后的终端默认版本", systemImage: "terminal")
                    Spacer()
                    Picker("终端默认版本", selection: $session.replacement) {
                        Text("请选择…").tag(BrewDefault.unchanged)
                        ForEach(plan.replacements, id: \.self) { version in
                            Text("PHP " + version).tag(BrewDefault.version(version))
                        }
                        Text("取消默认，跟随 PATH").tag(BrewDefault.reset)
                    }.labelsHidden().frame(width: 212)
                }.padding(12).background(Palette.selected, in: RoundedRectangle(cornerRadius: 9))
            }
            Text(impact(plan)).font(.system(size: 12.5)).foregroundStyle(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true).lineSpacing(3).textSelection(.enabled)
            Label("Homebrew 预检", systemImage: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.green)
            console(request.command, output: plan.summary)
        }.padding(.horizontal, 24).padding(.vertical, 20)
    }

    private func impact(_ plan: BrewPlan) -> String {
        let request = plan.request
        var notes = [String]()
        switch action {
        case .install:
            if let owner = plan.replacesAlias {
                notes.append("当前 \(request.formula.name) 是 PHP \(owner) 的旧别名。安装后，使用旧别名的终端会指向新版本，原版本仍可独立使用。")
            }
            notes.append("安装到 \(session.manager.brew.prefix.path)/opt/\(request.formula.name)，保留终端默认设置。")
        case .upgrade:
            if request.changesBranch {
                notes.append("本次会跨 PHP 分支升级，现有扩展和配置不会自动迁移。")
            }
            notes.append(plan.wasDefault ? "验证成功后将终端默认版本更新为 PHP \(request.version)。" : "保留原有终端默认设置。")
            notes.append("请检查扩展兼容性，按需重启常驻 PHP 服务。")
        case .remove:
            if request.current?.linked == true {
                notes.append("此版本还提供 Homebrew 的全局 php 等命令，卸载后这些链接会被移除。")
            }
            notes.append("App 不会额外删除 php.ini、扩展目录或无关依赖。")
        }
        if request.item.release?.development == true { notes.append("这是开发构建。") }
        if request.item.release?.deprecated == true { notes.append("此配方已被标记为弃用。") }
        if action != .remove { notes.append("Homebrew 可能同时安装或更新所需依赖。") }
        return notes.joined(separator: " ")
    }

    private func console(_ command: String, output: String, follow: Bool = false) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !command.isEmpty { Text(command).foregroundStyle(Palette.ink) }
                    if !output.isEmpty { Text(output).foregroundStyle(Palette.secondary).id("output") }
                }.font(.system(size: 11.5, design: .monospaced)).lineSpacing(2).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.onChange(of: output) { _, _ in if follow { reader.scrollTo("output", anchor: .bottom) } }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).stroke(Palette.line) }
    }

    @ViewBuilder private var footer: some View {
        HStack(spacing: 12) {
            if session.locked {
                Text("请等待 Homebrew 完成，期间不要退出应用。").font(.callout).foregroundStyle(Palette.secondary)
                Spacer()
            } else if session.phase == .complete || session.phase == .current {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            } else if session.phase == .failed {
                Button("复制错误信息") { model.copy(session.message) }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("重新检查") { session.load() }
            } else {
                if session.phase == .review && action == .install {
                    Button("重新选择版本") { session.back() }.buttonStyle(.link)
                } else if session.phase == .choosing {
                    Text(session.catalog.warning.isEmpty ? "预检后再确认安装" : session.catalog.warning)
                        .font(.callout).foregroundStyle(Palette.secondary).lineLimit(1)
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                if session.phase == .choosing || session.phase == .trust {
                    let blocked = session.phase == .choosing && session.block != nil
                    primary(session.selected?.requiresTrust == true ? "信任并检查…" : "检查安装", disabled: blocked) {
                        session.check()
                    }
                } else if session.phase == .review, let request = session.plan?.request {
                    let text = action == .remove ? "卸载 PHP…" : action == .upgrade ? "升级到 " + (request.item.release?.keg ?? "") :
                        "安装 PHP " + request.version
                    primary(text, disabled: !session.canCommit || model.busy, destructive: action == .remove) {
                        session.submit(model: model)
                    }
                }
            }
        }
    }

    private func primary(_ title: String, disabled: Bool, destructive: Bool = false,
                         perform: @escaping () -> Void) -> some View {
        Button(role: destructive ? .destructive : nil, action: perform) {
            Text(title).fontWeight(.semibold).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, 15).frame(height: 30)
                .background(destructive ? Color(red: 0.78, green: 0.16, blue: 0.18) : Palette.action,
                            in: RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.45 : 1)
    }
}
