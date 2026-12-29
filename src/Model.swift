import AppKit
import SwiftUI

enum Scope: String, CaseIterable {
    case all = "全部", editable = "可管理", enabled = "已启用", disabled = "未启用"
    func includes(_ module: Module) -> Bool {
        switch self {
        case .all: return true
        case .editable: return module.edit != nil
        case .enabled: return module.loaded
        case .disabled: return !module.loaded
        }
    }
}
struct Detail: Identifiable {
    let id: String
    let title: String
    let version: String
}

@MainActor
final class Model: ObservableObject {
    @Published var data = Inventory() {
        didSet {
            hasScanned = true
            refreshFPM(force: true)
            guard data.version(browsingID) == nil else { return }
            browsingID = data.version(data.selected)?.id ?? data.versions.first?.id
            versionSearch = ""
        }
    }
    @Published private(set) var hasScanned = false
    @Published private(set) var browsingID: String?
    @Published var versionSearch = ""
    @Published var findVersionRequest = 0
    @Published var revealVersion = 0
    @Published var busy = false
    @Published var issue = ""
    @Published var notice = ""
    @Published var updating: String?
    @Published var extensionError: String?
    @Published private(set) var fpmStates = [String: FPMStatus]()
    @Published private(set) var fpmOperation: (version: String, action: FPMAction)?
    @Published var fpmError: String?
    @Published var portSession: FPMPortSession?
    static var fpmExecuting = false
    private var serviceScan = 0
    private var scanningServices = false
    private let resolveFPM: @Sendable (Runtime) -> FPMTarget?
    @Published var search = ""
    @Published var filter = Scope.all
    @Published var detail: Detail?
    @Published var packageRoute: PackageRoute?
    @Published var brewSession: BrewSession?
    @Published var resetPrompt = false
    @Published var terminalSetup = false
    @Published var findRequest = 0
    let backend: LocalPHP
    private let homebrew: Homebrew?
    private var noticeTask: Task<Void, Never>?
    private var lastScan = Date.distantPast

    init(backend: LocalPHP = LocalPHP(), homebrew: Homebrew? = nil,
         fpmResolver: (@Sendable (Runtime) -> FPMTarget?)? = nil) {
        self.backend = backend
        self.homebrew = homebrew
        self.resolveFPM = fpmResolver ?? { runtime in
            FPMTarget.discover(runtime, brew: homebrew ?? Model.brew(for: runtime), home: backend.home)
        }
    }
    var current: Runtime? { data.version(browsingID) }
    var shownVersions: [Runtime] {
        let term = versionSearch.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "php", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "@ "))
        guard !term.isEmpty else { return data.versions }
        return data.versions.filter { $0.version.lowercased().contains(term) }
    }
    var sheetOpen: Bool {
        detail != nil || packageRoute != nil || brewSession != nil || resetPrompt || terminalSetup || fpmError != nil || portSession != nil
    }
    var filtered: [Module] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return (current?.orderedModules ?? []).filter { module in
            filter.includes(module) && (query.isEmpty || module.display.localizedCaseInsensitiveContains(query)
                || module.version?.localizedCaseInsensitiveContains(query) == true)
        }
    }

    /// Viewing a version never writes configuration.
    func browse(_ id: String, clearingSearch: Bool = false) {
        guard !sheetOpen, data.version(id) != nil else { return }
        if clearingSearch { versionSearch = "" }
        if browsingID != id {
            noticeTask?.cancel()
            notice = ""
            browsingID = id
        }
        revealVersion += 1
    }

    func stepVersion(_ offset: Int) {
        let list = shownVersions
        guard !list.isEmpty else { return }
        let index = list.firstIndex(where: { $0.id == browsingID }) ?? (offset < 0 ? list.count : -1)
        browse(list[min(max(index + offset, 0), list.count - 1)].id)
    }

    func installPackage(name: String = "") {
        guard !busy, !sheetOpen, let current else { return }
        packageRoute = PackageRoute(.install, runtime: current, name: name)
    }

    private nonisolated static func brew(for runtime: Runtime?) -> Homebrew {
        if let runtime, let found = Homebrew.roots.first(where: { runtime.php.path.hasPrefix($0.prefix.path + "/opt/") }) {
            return found
        }
        return .system
    }

    func canManagePHP(_ runtime: Runtime) -> Bool {
        BrewInstallation(runtime, in: homebrew ?? Self.brew(for: runtime)) != nil
    }

    func managePHP(_ action: BrewAction, runtime: Runtime? = nil, query: String = "") {
        guard !busy, !sheetOpen else { return }
        let tool = homebrew ?? Self.brew(for: runtime)
        let target = runtime.flatMap { BrewInstallation($0, in: tool) }
        guard action == .install ? runtime == nil : target != nil else { return }
        brewSession = BrewSession(manager: BrewManager(brew: tool, local: backend), action: action, current: target,
                                  inventory: data, query: query)
    }

    func updateAfterBrew(_ result: BrewResult, action: BrewAction) {
        data = result.inventory
        if let focus = result.focus, data.version(focus) != nil { browsingID = focus }
        if action == .install { clearFilters() }
        versionSearch = ""
        revealVersion += 1
        lastScan = Date()
    }

    func clearFilters() { search = ""; filter = .all }

    func refreshIfNeeded() {
        guard !sheetOpen, !busy else { return }
        if Date().timeIntervalSince(lastScan) > 20 || backend.defaultVersion != data.selected { refresh() }
        else { refreshFPM() }
    }

    func fpmStatus(_ runtime: Runtime) -> FPMStatus {
        fpmStates[runtime.id] ?? FPMStatus(state: .checking)
    }

    func editPort(in runtime: Runtime) {
        guard !busy, !sheetOpen, fpmStatus(runtime).canEditPort, let target = fpmStatus(runtime).target else { return }
        guard !data.incomplete else {
            fpmError = "部分 PHP 版本未能检测，无法确认配置是否独立。请刷新后重试。"
            return
        }
        let versions = data.versions, resolve = resolveFPM
        portSession = FPMPortSession(target: target) {
            FPMManager(targets: versions.compactMap(resolve))
        }
    }

    func savePort(_ session: FPMPortSession) {
        guard !busy, portSession === session, session.canSave,
              let plan = session.plan, let entry = session.entry, let port = session.port else { return }
        let version = plan.target.version, start = session.startAfterSaving, manager = session.manager
        serviceScan += 1
        scanningServices = false
        busy = true
        Self.fpmExecuting = true
        session.saving = true
        session.problem = ""
        Task {
            defer {
                session.saving = false
                Self.fpmExecuting = false
                busy = false
                refreshFPM()
            }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try plan.apply(entry, port: port, start: start, manager: manager())
                }.value
                fpmStates[version] = result
                portSession = nil
                let suffix = result.running ? "，服务已运行" : "，下次启动生效"
                show("PHP \(version) 的 FPM 端口已改为 \(port)" + suffix)
            } catch {
                session.problem = error.localizedDescription
            }
        }
    }

    /// Poll all versions together. Discard a late reply after an operation
    /// or an inventory change, including a Homebrew patch update.
    func refreshFPM(force: Bool = false) {
        guard fpmOperation == nil, force || !scanningServices else { return }
        serviceScan += 1
        let scan = serviceScan, versions = data.versions, resolve = resolveFPM
        scanningServices = true
        Task {
            let result = await Task.detached(priority: .utility) {
                var states = FPMManager(targets: versions.compactMap(resolve)).snapshot()
                for version in versions where states[version.id] == nil {
                    states[version.id] = FPMStatus(state: .unavailable, detail: "未找到此版本对应的 PHP-FPM。")
                }
                return states
            }.value
            guard scan == serviceScan else { return }
            scanningServices = false
            if fpmStates != result { fpmStates = result }
        }
    }

    func controlFPM(_ action: FPMAction, in runtime: Runtime) {
        let expected = fpmStatus(runtime)
        guard !busy, !sheetOpen, expected.allows(action), expected.target?.version == runtime.id else { return }
        let versions = data.versions, resolve = resolveFPM
        serviceScan += 1
        scanningServices = false
        busy = true
        Self.fpmExecuting = true
        fpmOperation = (runtime.id, action)
        notice = ""
        Task {
            defer {
                fpmOperation = nil
                Self.fpmExecuting = false
                busy = false
                refreshFPM()
            }
            do {
                let status = try await Task.detached(priority: .userInitiated) {
                    try FPMManager(targets: versions.compactMap(resolve)).perform(action, expected: expected)
                }.value
                fpmStates[runtime.id] = status
                show("PHP \(runtime.id) 的 FPM 已\(action.rawValue)")
            } catch {
                fpmError = "PHP \(runtime.id) 无法\(action.rawValue) FPM。\n" + error.localizedDescription
            }
        }
    }

    func refresh() {
        guard !busy else { return }
        busy = true
        issue = ""
        let local = backend
        Task {
            defer { busy = false }
            do {
                data = try await Task.detached(priority: .userInitiated) { try local.scan(allowEmpty: true) }.value
                lastScan = Date()
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    func setDefault(_ version: String?) {
        guard !busy, version == nil || data.versions.contains(where: { $0.version == version }) else { return }
        let local = backend
        busy = true
        issue = ""
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .userInitiated) { try local.changeDefault(version) }.value
                data.selected = local.defaultVersion
                data.warnings.removeAll { $0.hasPrefix("原默认版本 ") }
                show(version.map { "已设为默认 PHP " + $0 + "  ·  首次使用可在「PHP」菜单查看终端设置" } ?? "已取消默认版本")
            } catch {
                data.selected = local.defaultVersion
                issue = error.localizedDescription
            }
        }
    }

    func toggle(_ module: Module, in runtime: Runtime, to enabled: Bool) {
        guard !busy, runtime.id == browsingID, module.edit != nil, module.loaded != enabled else { return }
        busy = true
        updating = runtime.id + "/" + module.id
        issue = ""
        extensionError = nil
        let action = enabled ? "启用" : "禁用"
        let local = backend
        Task {
            defer { updating = nil; busy = false }
            do {
                data = try await Task.detached(priority: .userInitiated) {
                    try local.setExtension(module, in: runtime, enabled: enabled)
                }.value
                lastScan = Date()
                let hint = fpmStatus(runtime).running ? "，重启 PHP-FPM 后服务生效" : ""
                show("PHP \(runtime.version) 已\(action) \(module.display)" + hint)
            } catch {
                extensionError = "PHP \(runtime.version) 无法\(action) \(module.display)。\n" + error.localizedDescription
                if let snapshot = try? await Task.detached(priority: .userInitiated, operation: { try local.scan() }).value {
                    data = snapshot
                }
            }
        }
    }

    func copy(_ text: String, notice: String? = nil) {
        NSPasteboard.general.clearContents()
        let success = NSPasteboard.general.setString(text, forType: .string)
        show(success ? (notice ?? "已复制  " + text) : "无法写入剪贴板")
    }

    func show(_ message: String) {
        noticeTask?.cancel()
        notice = message
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if !Task.isCancelled { notice = "" }
        }
    }
}

enum Palette {
    static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { style in
            let value = style.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                           blue: CGFloat(value & 255) / 255, alpha: 1)
        })
    }
    static let background = adaptive(0xF5F6FA, 0x1C1D23)
    static let card = adaptive(0xFFFFFF, 0x25262F)
    static let tint = adaptive(0x5C50C9, 0xB5ACFF)
    static let line = adaptive(0xE1E3EC, 0x3D3D49)
    static let subtle = adaptive(0xF8F9FC, 0x2C2D36)
    static let selected = adaptive(0xECEAFF, 0x393458)
    static let sidebar = adaptive(0xF4F5FA, 0x1D1E25)
    static let highlight = adaptive(0xE6E3FC, 0x3A3558)
    static let pane = adaptive(0xFFFFFF, 0x23242C)
    static let ink = adaptive(0x222437, 0xF4F3FC)
    static let secondary = adaptive(0x60667A, 0xB5B7C7)
    static let green = adaptive(0x0E986D, 0x57D6A3)
    static let muted = adaptive(0x9499AD, 0x979AAC)
    static let action = Color(red: 0.36, green: 0.30, blue: 0.78)
}

typealias ViewState<Value> = SwiftUI.State<Value>
