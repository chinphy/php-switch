import SwiftUI

struct PackagePicker: View {
    @ObservedObject var session: PackageSession
    let target: Runtime

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                TextField(session.method == .pie ? "搜索扩展或 vendor/package" : "搜索扩展名",
                          text: Binding(get: { session.query }, set: { session.query = $0; session.selectSearchResult() }))
                    .textFieldStyle(.plain)
                    .onSubmit { session.selectSearchResult() }
                if !session.query.isEmpty {
                    Button { session.query = ""; session.selectSearchResult() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                    }.buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            }.padding(.horizontal, 10).frame(height: 33)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).stroke(Palette.line) }
            let options = session.choices
            HStack {
                Text(session.query.isEmpty ? "常用扩展" : "搜索结果")
                Spacer()
                if session.indexError {
                    Button("重试目录") { Task { await session.loadCatalog() } }.buttonStyle(.link)
                } else {
                    Text(session.query.isEmpty ? "共 \(options.count) 项" : "\(options.count) 项")
                }
            }.font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.secondary)
            if options.isEmpty {
                Text(session.indexError ? "目录加载失败，请重试。" : "没有匹配的扩展")
                    .foregroundStyle(Palette.secondary).font(.callout)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(options, id: \.self) { name in
                            if name == options.dropFirst(session.method.popular.count).first && session.query.isEmpty {
                                Text("其他扩展").font(.caption).foregroundStyle(Palette.secondary).padding(.vertical, 5)
                            }
                            let selected = session.name == name
                            let id = session.method.hint(for: name)
                            Button { session.select(name) } label: {
                                HStack(spacing: 8) {
                                    ModuleIcon(id: id)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(ExtensionPackage(id)?.label ?? id)
                                            .font(.system(size: 13, weight: selected ? .semibold : .regular))
                                            .lineLimit(1).truncationMode(.tail)
                                        if session.method == .pie {
                                            Text(name).font(.system(size: 10.5)).foregroundStyle(Palette.secondary)
                                                .lineLimit(1).truncationMode(.middle)
                                        }
                                    }
                                    Spacer(minLength: 1)
                                    if let module = target.modules[id] {
                                        Text(module.builtIn ? "内置" : "已安装").fixedSize()
                                            .font(.system(size: 10)).foregroundStyle(Palette.secondary)
                                    }
                                }.foregroundStyle(selected ? Palette.tint : Palette.ink)
                                    .padding(.horizontal, 8).frame(height: session.method == .pie ? 47 : 36)
                                    .background(selected ? Palette.tint.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).help(name)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.padding(.trailing, 5)
                }.id(session.method.rawValue + session.query)
            }
        }
        .frame(width: 233)
        .task(id: session.method) { await session.loadCatalog() }
    }
}

struct ReleasePicker: View {
    @ObservedObject var session: PackageSession
    @ViewState private var open = false
    @ViewState private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("目标版本").font(.system(size: 13, weight: .semibold))
                Spacer()
                if session.fetching {
                    ProgressView().controlSize(.small)
                } else if !session.lookupError.isEmpty {
                    Button("重试") { Task { await session.loadVersions(session.name) } }
                        .buttonStyle(.link)
                } else if let latest = session.latest {
                    Button("最新稳定版  " + latest.version) { session.versionInput = "" }
                        .buttonStyle(.plain).foregroundStyle(Palette.tint).font(.system(size: 12))
                }
            }
            HStack(spacing: 8) {
                Image(systemName: "tag").foregroundStyle(Palette.secondary)
                TextField(session.latest.map { "自动选择 " + $0.version } ?? "输入完整版本号", text: $session.versionInput)
                    .font(.system(size: 13, design: .monospaced)).textFieldStyle(.plain)
                    .accessibilityLabel("指定扩展版本")
                if !session.versionInput.isEmpty {
                    Button { session.versionInput = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                    }.buttonStyle(.plain).accessibilityLabel("恢复最新稳定版")
                }
                Divider().frame(height: 17)
                Button { search = ""; open = true } label: {
                    HStack(spacing: 5) {
                        Text("选择版本").font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }.foregroundStyle(Palette.tint).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(session.releases.isEmpty)
                .popover(isPresented: $open, arrowEdge: .bottom) {
                    VStack(spacing: 10) {
                        TextField("筛选版本号", text: $search).textFieldStyle(.roundedBorder)
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                let filtered = session.releases.filter { search.isEmpty || $0.version.localizedCaseInsensitiveContains(search) }
                                if filtered.isEmpty { Text("未找到此版本").foregroundStyle(.secondary).padding() }
                                ForEach(filtered) { release in
                                    Button { session.versionInput = release.version; open = false } label: {
                                        HStack {
                                            Text(release.version).font(.system(size: 13, design: .monospaced))
                                            Spacer()
                                            Text(release.stable ? "稳定版" : "预发布").font(.caption)
                                                .foregroundStyle(release.stable ? Palette.secondary : Color.orange)
                                            if session.selected == release { Image(systemName: "checkmark").foregroundStyle(Palette.tint) }
                                        }.padding(.horizontal, 10).frame(height: 30)
                                            .background(session.selected == release ? Palette.selected : .clear, in: RoundedRectangle(cornerRadius: 7))
                                            .contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }
                            }
                        }
                    }.padding(12).frame(width: 255, height: 285).background(Palette.background)
                }
            }.padding(.horizontal, 11).frame(height: 38)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.line) }
        }
    }
}
