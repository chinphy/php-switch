import SwiftUI

struct BrewPicker: View {
    @ObservedObject var session: BrewSession

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                SearchField(prompt: "搜索 PHP 版本", text: $session.query, shortcut: "", request: 0)
                    .onChange(of: session.query) { _, _ in session.match() }
                HStack {
                    Text("版本列表")
                    Spacer()
                    Text("共 \(session.choices.count) 项")
                }.font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary).padding(.horizontal, 3)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(session.choices) { item in row(item).id(item.id) }
                        }
                    }.onChange(of: session.selected?.id, initial: true) { _, id in
                        if let id { reader.scrollTo(id) }
                    }
                }
            }.frame(width: 232)
            Divider()
            if let item = session.selected, session.choices.contains(item) {
                details(item)
            } else {
                VStack(spacing: 14) {
                    Image(systemName: "magnifyingglass").font(.title).foregroundStyle(Palette.muted)
                    Text("没有匹配的 PHP 版本").font(.headline)
                    Button("清除搜索") { session.query = "" }
                    if session.sources.count > 1 {
                        let next: BrewSource = session.source == .core ? .extra : .core
                        Button("在 \(next.title) 中查找") { session.source = next }.buttonStyle(.link)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func row(_ item: BrewEntry) -> some View {
        let selected = item.id == session.selected?.id
        let other = session.manager.occupant(item, inventory: session.inventory)
        let label: String
        if let other {
            label = BrewFormula.branch(of: other.version) == item.branch ? "已装 " + other.version : "配方占用"
        } else if item.release?.disabled == true { label = "已停用" }
        else if item.release?.deprecated == true { label = "已弃用" }
        else if item.release?.development == true { label = "开发版" }
        else if item.requiresTrust { label = "需信任" }
        else { label = "" }
        return Button { session.select(item) } label: {
            HStack(spacing: 9) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Palette.tint : Palette.muted).font(.system(size: 14))
                Text(item.title).font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected ? Palette.tint : Palette.ink)
                Spacer(minLength: 2)
                if !label.isEmpty {
                    Text(label).font(.system(size: 11)).foregroundStyle(Palette.secondary)
                }
            }.padding(.horizontal, 10).frame(height: 39)
                .background(selected ? Palette.highlight : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(item.title + " " + label)
            .accessibilityAddTraits(selected ? .isSelected : []).help(item.id)
    }

    private func details(_ item: BrewEntry) -> some View {
        let blocked = session.block
        let key = item.formula
        let path = session.manager.brew.prefix.appendingPathComponent("opt/" + key.name + "/bin/php").path
        return VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 12) {
                Image(systemName: "terminal.fill").font(.system(size: 22)).foregroundStyle(Palette.tint)
                    .frame(width: 45, height: 45).background(Palette.selected, in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 10) {
                        Text(item.title).font(.system(size: 20, weight: .bold, design: .rounded))
                        if item.release?.disabled == false && blocked == nil {
                            Text("可安装").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Palette.green)
                                .padding(.horizontal, 8).frame(height: 20)
                                .background(Palette.green.opacity(0.09), in: Capsule())
                        }
                    }
                    Text(item.id).font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Palette.secondary).textSelection(.enabled)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                fact("配方来源", key.source.title)
                fact("提供版本", item.release?.keg ?? "信任后读取确切版本")
                fact("安装路径", path)
            }
            Spacer(minLength: 2)
            VStack(alignment: .leading, spacing: 8) {
                if let blocked {
                    hint("info.circle", blocked)
                } else if item.requiresTrust {
                    hint("checkmark.shield", "第三方配方需要单独信任。确认后可查看确切版本和依赖，再决定是否安装。")
                } else {
                    if item.release?.development == true { hint("exclamationmark.triangle", "此配方使用 PHP 开发构建。") }
                    if item.release?.deprecated == true { hint("exclamationmark.triangle", "Homebrew 已将此配方标记为弃用。") }
                    hint("square.stack.3d.up", "与其他 PHP 版本并存，安装后可独立管理扩展。")
                    hint("terminal", session.inventory.selected.map { "终端默认版本保持为 PHP \($0)。" } ?? "保留终端 PATH 设置。")
                }
            }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 11))
        }.padding(.vertical, 6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(spacing: 14) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(Palette.secondary).frame(width: 58, alignment: .leading)
            Text(value).font(.system(size: 12, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).help(value).textSelection(.enabled)
        }.frame(height: 22)
    }

    private func hint(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).frame(width: 16).foregroundStyle(Palette.tint)
            Text(text).fixedSize(horizontal: false, vertical: true).lineSpacing(2)
        }.font(.system(size: 12)).foregroundStyle(Palette.secondary)
    }
}
