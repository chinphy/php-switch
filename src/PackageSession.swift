import SwiftUI
import AppKit

struct PackageRoute: Identifiable {
    let id = UUID()
    let action: PackageAction
    let version: String
    let name: String
    init(_ action: PackageAction, runtime: Runtime, name: String = "") {
        self.action = action
        self.version = runtime.id
        self.name = name
    }
}

@MainActor
final class PackageSession: ObservableObject {
    static var executing = false
    enum Phase { case choosing, running, complete, failed }
    let route: PackageRoute
    var runtimeID: String { route.version }
    @Published private(set) var method: PackageSource
    @Published private(set) var name: String
    @Published private var resolved: ExtensionPackage?
    @Published var query = ""
    @Published var catalog = [String]()
    @Published var indexError = false
    @Published var fetching = false
    @Published var lookupError = ""
    @Published var releases = [PackageRelease]()
    @Published var loadedName = ""
    @Published var versionInput = ""
    @Published var enable = true
    @Published var phase: Phase = .choosing
    @Published var step: PackageStep = .inspect
    @Published var line = ""
    @Published var message = ""
    @Published var stopping = false
    private var currentTask: Task<Inventory, Error>?

    init(route: PackageRoute) {
        self.route = route
        let pie = route.action != .remove && route.name == "swow"
        method = pie ? .pie : .pecl
        let id = route.name.isEmpty ? "apcu" : route.name
        name = pie ? (PIEIndex.preferred[id] ?? "") : id
        if (route.action == .install && !route.name.isEmpty) || (route.action == .upgrade && pie) { query = id }
    }

    var searchTerm: String { query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
    var matchesSearch: Bool {
        !name.isEmpty && (searchTerm.isEmpty || name.contains(searchTerm) || method.hint(for: name).contains(searchTerm))
    }
    var choices: [String] {
        let popular = method.popular
        let all = Set(catalog + popular)
        let q = searchTerm
        if q.isEmpty { return popular + all.subtracting(popular).sorted() }
        func rank(_ key: String) -> Int {
            if key == q || (method == .pie && PIEIndex.preferred[q] == key) { return 0 }
            if method.hint(for: key) == q { return 1 }
            return key.hasPrefix(q) ? 2 : 3
        }
        return all.filter { $0.contains(q) || method.hint(for: $0).contains(q) }.sorted {
            let a = rank($0), b = rank($1)
            return a == b ? $0 < $1 : a < b
        }
    }

    func changeSource(_ next: PackageSource) {
        guard next != method, phase == .choosing, route.action != .remove else { return }
        let previousQuery = searchTerm
        let keepSelection = route.action == .upgrade || matchesSearch
        let id = route.action == .upgrade ? route.name : (keepSelection ? package?.id : previousQuery)
        method = next
        catalog = []
        indexError = false
        let key: String?
        if let id, !id.isEmpty {
            if next == .pie {
                key = PIEIndex.preferred[id]
            } else {
                key = id == "swow" ? nil : ExtensionPackage(id)?.id
            }
        } else { key = nil }
        query = key == nil || !previousQuery.isEmpty || route.action == .upgrade ? (id ?? previousQuery) : ""
        // Keep a typed version only when the user is looking at the same extension.
        select(key ?? "", preserveVersion: keepSelection || name.isEmpty)
    }

    func select(_ key: String, preserveVersion: Bool = false) {
        if name == key && !preserveVersion { return }
        if !preserveVersion { versionInput = "" }
        name = key
        resolved = nil
        loadedName = ""
        lookupError = ""
        fetching = !key.isEmpty
        releases = []
        message = ""
    }

    func selectSearchResult() {
        if !searchTerm.isEmpty, let first = choices.first, first != name {
            select(first, preserveVersion: name.isEmpty && method.hint(for: first) == searchTerm)
        } else if searchTerm.isEmpty && name.isEmpty, let first = choices.first {
            select(first)
        }
    }

    var package: ExtensionPackage? {
        if let resolved, loadedName == name { return resolved }
        if method == .pecl { return ExtensionPackage(name.isEmpty ? "extension" : name) }
        return ExtensionPackage(method.hint(for: name), pie: name) ?? ExtensionPackage("extension")
    }
    var latest: PackageRelease? { loadedName == name ? releases.first(where: \.stable) : nil }
    var requested: String { versionInput.trimmingCharacters(in: .whitespacesAndNewlines) }
    var selected: PackageRelease? {
        guard !name.isEmpty, loadedName == name else { return nil }
        return try? PackageRelease.choose(requested, from: releases)
    }
    var selectionError: String? {
        if !lookupError.isEmpty { return lookupError }
        guard loadedName == name, !fetching else { return nil }
        do { _ = try PackageRelease.choose(requested, from: releases); return nil }
        catch {
            if PackageRelease.valid(PackageRelease.clean(requested)) {
                return method.rawValue + " 中没有版本 " + requested + "，请切换安装方式或重新选择版本。"
            }
            return error.localizedDescription
        }
    }
    func loadCatalog() async {
        let source = method
        do {
            let names = try await PackageCatalog.names(source)
            guard !Task.isCancelled, source == method, phase == .choosing else { return }
            catalog = names
            indexError = false
            if name.isEmpty, !searchTerm.isEmpty {
                // A source change may have no compatible package. Never substitute a
                // similarly named package or erase the typed version without a click.
                if let exact = choices.first(where: { method.hint(for: $0) == searchTerm || $0 == searchTerm }) {
                    select(exact, preserveVersion: true)
                }
            } else if !matchesSearch || names.contains(searchTerm) { selectSearchResult() }
        } catch {
            if !Task.isCancelled && source == method { indexError = true }
        }
    }

    func loadVersions(_ id: String) async {
        guard !id.isEmpty, route.action != .remove, name == id else { return }
        let source = method
        fetching = true
        lookupError = ""
        loadedName = ""
        releases = []
        do {
            try await Task.sleep(nanoseconds: 300_000_000)
            let (ext, options) = try await PackageCatalog.versions(id, method: source)
            guard !Task.isCancelled, id == name, source == method else { return }
            resolved = ext
            releases = options
            loadedName = id
        } catch {
            guard !Task.isCancelled, id == name, source == method else { return }
            lookupError = error.localizedDescription
        }
        fetching = false
    }
    func request(_ runtime: Runtime) -> PackageRequest? {
        guard let package else { return nil }
        let action = route.action == .install && runtime.modules[package.id] != nil ? PackageAction.upgrade : route.action
        return PackageRequest(runtime: runtime, package: package, action: action, release: selected,
                              enable: enable, exact: !requested.isEmpty)
    }

    func instruction(for item: PackageRequest) -> String? {
        guard matchesSearch && item.package == package && item.runtime.id == runtimeID else {
            return "请从搜索结果中选择扩展。"
        }
        if item.action != .remove {
            if let error = selectionError { return error }
            guard resolved == item.package, loadedName == name else { return "正在读取发布版本…" }
            if method == .pie && PackageBuild.pieTool == nil { return "未找到 PIE，请安装 PIE 或改用 PECL。" }
            if route.action == .upgrade && route.name != item.package.id {
                return "所选包提供 \(item.package.label)，请选择 \(route.name) 对应的包。"
            }
        }
        if let existing = item.current {
            if let reason = PackageRequest.restriction(existing, in: item.runtime) { return reason }
        } else if item.action != .install { return "该版本没有此扩展。" }
        if item.action == .remove { return nil }
        if let conflict = item.conflict, item.activeAfter { return "请先关闭 \(conflict)，或取消安装后启用。" }
        guard let release = item.release else { return "正在读取发布版本…" }
        if let installed = item.current?.version {
            if PackageRelease.matches(installed, release.version) {
                return requested.isEmpty ? "已经是最新稳定版。" : "此版本已安装。"
            }
            if !item.exact && installed.compare(release.version, options: .numeric) == .orderedDescending {
                return "当前版本高于稳定版，请手动选择目标版本。"
            }
        }
        return nil
    }

    func submit(_ item: PackageRequest, model: Model) {
        guard model.browsingID == runtimeID, !model.busy, !Self.executing, phase == .choosing, instruction(for: item) == nil,
              item.release == selected, item.enable == enable else { return }
        phase = .running
        step = .inspect
        stopping = false
        line = "PHP " + item.runtime.version
        model.busy = true
        Self.executing = true
        model.issue = ""
        let local = model.backend
        let progress: PackageProgress = { [weak self] step, detail in
            Task { @MainActor in
                guard let self, self.phase == .running else { return }
                self.step = step
                self.line = detail
            }
        }
        let job = Task.detached(priority: .userInitiated) { try local.manage(item, progress: progress) }
        currentTask = job
        Task {
            defer { model.busy = false; Self.executing = false; currentTask = nil }
            do {
                let data = try await job.value
                model.data = data
                let label = item.package.label
                let action: String
                if let release = item.release, item.action != .remove {
                    action = "\(label) \(release.version) 已\(item.action == .install ? "安装" : "更新")，" +
                        (item.activeAfter ? "扩展已启用。" : "扩展未启用。")
                } else { action = label + " 已卸载。" }
                let via = item.action == .remove ? "" : (item.package.pieName == nil ? "PECL · " : "PIE · ")
                message = "PHP " + item.runtime.id + " · " + via + action
                if model.fpmStatus(item.runtime).running {
                    message += "如服务使用相同配置，请重启此版本的 PHP-FPM。"
                }
                model.show(message)
                if item.action == .install { model.clearFilters() }
                phase = .complete
            } catch is CancellationError {
                message = "已停止构建，未修改 PHP 配置。"
                phase = .choosing
                model.show(message)
            } catch {
                message = error.localizedDescription
                if let data = try? await Task.detached(priority: .userInitiated, operation: { try local.scan() }).value {
                    model.data = data
                }
                phase = .failed
            }
        }
    }

    func cancel() {
        guard phase == .running && step != .commit else { return }
        stopping = true
        currentTask?.cancel()
    }
}
