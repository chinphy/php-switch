import SwiftUI

@MainActor
final class BrewSession: ObservableObject, Identifiable {
    enum Phase { case loading, choosing, trust, checking, review, current, running, complete, failed }
    private enum Response {
        case catalog(BrewCatalog), trust(BrewEntry), review(BrewPlan), current(String)
    }

    static var executing = false
    let manager: BrewManager
    let action: BrewAction
    let current: BrewInstallation?
    let inventory: Inventory
    @Published private(set) var phase: Phase = .loading
    @Published private(set) var catalog = BrewCatalog()
    @Published private(set) var selected: BrewEntry?
    @Published private(set) var plan: BrewPlan?
    @Published private(set) var progress = ""
    @Published private(set) var message = ""
    @Published private(set) var authorizing = false
    @Published var source: BrewSource = .core
    @Published var query: String
    @Published var replacement: BrewDefault = .unchanged
    @Published var confirmingTrust = false
    @Published var confirmingRemoval = false
    private var pending: Task<Response, Error>?

    init(manager: BrewManager, action: BrewAction, current: BrewInstallation?, inventory: Inventory, query: String) {
        self.manager = manager
        self.action = action
        self.current = current
        self.inventory = inventory
        self.query = query
    }

    var locked: Bool { phase == .running || authorizing }
    var sources: [BrewSource] {
        BrewSource.allCases.filter { tap in catalog.entries.contains { $0.formula.source == tap } }
    }
    var choices: [BrewEntry] {
        let term = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "php@", with: "").replacingOccurrences(of: "php ", with: "")
        return catalog.entries.filter {
            $0.formula.source == source && (term.isEmpty || $0.id.contains(term) || $0.title.lowercased().contains(term))
        }
    }
    var block: String? {
        guard let selected else { return "请选择 PHP 版本。" }
        return manager.installBlock(selected, inventory: inventory)
    }

    func select(_ entry: BrewEntry) {
        guard phase == .choosing, choices.contains(entry) else { return }
        selected = entry
    }

    func match(keepingBranch: Bool = false) {
        guard phase == .choosing else { return }
        let options = choices
        if keepingBranch, let old = selected?.branch, let same = options.first(where: { $0.branch == old }) {
            selected = same
            return
        }
        selected = options.first {
            $0.release?.deprecated != true && $0.release?.development != true &&
                manager.installBlock($0, inventory: inventory) == nil
        } ?? options.first
    }

    func load() {
        guard pending == nil, !locked else { return }
        phase = .loading
        plan = nil
        replacement = .unchanged
        message = ""
        let manager = manager, action = action, current = current
        perform {
            if action == .install { return .catalog(try manager.brew.catalog()) }
            guard let current else { throw LocalError("找不到所选 PHP 的 Homebrew 记录。") }
            let item: BrewEntry
            if action == .remove {
                // An uninstall uses the installed receipt and requires no new trust.
                item = BrewEntry(formula: current.formula, release: nil)
            } else {
                try manager.brew.verify()
                item = try manager.brew.entry(current.formula)
                if item.requiresTrust { return .trust(item) }
            }
            return try Self.prepare(manager, action, item, current)
        }
    }

    private nonisolated static func prepare(_ manager: BrewManager, _ action: BrewAction,
                                            _ item: BrewEntry, _ current: BrewInstallation?) throws -> Response {
        if action == .upgrade, let old = current, let release = item.release,
           release.keg.compare(old.keg, options: .numeric) != .orderedDescending {
            return .current("PHP \(old.version) 已是本机 Homebrew 配方提供的最新版本。")
        }
        let request = BrewRequest(action: action, item: item, current: current)
        return .review(try manager.plan(request))
    }

    func check(trust: Bool = false) {
        guard pending == nil, !locked, let selected,
              (phase == .choosing && choices.contains(selected) && block == nil) || phase == .trust else { return }
        if selected.requiresTrust && !trust { confirmingTrust = true; return }
        guard selected.requiresTrust == trust, !Self.executing else { return }
        let manager = manager, action = action, current = current
        if trust { Self.executing = true; authorizing = true }
        phase = .checking
        perform {
            var item = selected
            if trust {
                try manager.brew.trust(item.formula)
                item = try manager.brew.entry(item.formula)
                guard !item.requiresTrust else { throw LocalError("Homebrew 尚未确认此配方的信任状态。") }
            }
            return try Self.prepare(manager, action, item, current)
        }
    }

    private func perform(_ operation: @escaping @Sendable () throws -> Response) {
        let task = Task.detached(priority: .userInitiated, operation: operation)
        pending = task
        Task {
            defer {
                pending = nil
                if authorizing { authorizing = false; Self.executing = false }
            }
            do {
                let response = try await task.value
                guard !task.isCancelled else { return }
                switch response {
                case .catalog(let result):
                    catalog = result
                    if !sources.contains(source) { source = sources.first ?? .core }
                    phase = .choosing
                    if choices.isEmpty, !query.isEmpty, let other = sources.first(where: { $0 != source }) {
                        source = other
                    }
                    match()
                case .trust(let entry):
                    selected = entry
                    phase = .trust
                case .review(let preview):
                    plan = preview
                    selected = preview.request.item
                    if let index = catalog.entries.firstIndex(where: { $0.id == selected?.id }) {
                        catalog.entries[index] = preview.request.item
                    }
                    phase = .review
                case .current(let text):
                    message = text
                    phase = .current
                }
            } catch {
                guard !task.isCancelled else { return }
                message = error.localizedDescription
                phase = .failed
            }
        }
    }

    func back() {
        guard phase == .review, action == .install else { return }
        plan = nil
        phase = .choosing
    }

    func cancelQuery() {
        if !locked { pending?.cancel() }
    }

    var canCommit: Bool {
        guard phase == .review, let plan else { return false }
        if !plan.needsReplacement { return replacement == .unchanged }
        return replacement == .reset || plan.replacements.contains(replacement.target ?? "")
    }

    func submit(model: Model, confirmedRemoval: Bool = false) {
        guard model.brewSession === self, canCommit, let plan, !model.busy, !Self.executing else { return }
        if action == .remove && !confirmedRemoval { confirmingRemoval = true; return }
        Self.executing = true
        model.busy = true
        model.issue = ""
        phase = .running
        progress = "正在检查所选 PHP…"
        let manager = manager, replacement = replacement
        let report: BrewProgress = { [weak self] line in
            Task { @MainActor in
                guard let self, self.phase == .running else { return }
                self.progress = line
            }
        }
        let job = Task.detached(priority: .userInitiated) {
            try manager.apply(plan, replacement: replacement, progress: report)
        }
        Task {
            defer { model.busy = false; Self.executing = false }
            do {
                let result = try await job.value
                model.updateAfterBrew(result, action: action)
                message = result.note
                phase = .complete
            } catch {
                message = error.localizedDescription
                do {
                    model.data = try await Task.detached(priority: .userInitiated) {
                        try manager.local.scan(allowEmpty: true)
                    }.value
                } catch { model.issue = error.localizedDescription }
                phase = .failed
            }
        }
    }
}
