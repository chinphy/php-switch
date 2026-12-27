import SwiftUI
import AppKit

private extension FPMStatus.State {
    var color: Color {
        switch self {
        case .running, .external: return Palette.green
        case .waiting, .checking: return Palette.tint
        case .unknown, .failed: return Palette.adaptive(0xAC5308, 0xFFB477)
        case .stopped, .unavailable: return Palette.secondary
        }
    }
}

struct FPMIndicator: View {
    let status: FPMStatus
    let action: FPMAction?
    var compact = false

    var body: some View {
        let title = action.map { $0.rawValue + "中" } ?? status.state.rawValue
        let color = action == nil ? status.state.color : Palette.tint
        HStack(spacing: compact ? 4 : 6) {
            if action != nil {
                ProgressView().controlSize(.mini)
            } else if status.state == .stopped || status.state == .unavailable {
                Circle().strokeBorder(Palette.muted, lineWidth: 1.4).frame(width: 8, height: 8)
            } else {
                Circle().fill(color).frame(width: 7, height: 7)
            }
            Text((compact ? "FPM " : "") + title)
                .font(.system(size: compact ? 10.5 : 11.5, weight: .medium))
        }
        .foregroundStyle(color).fixedSize()
        .padding(.horizontal, compact ? 0 : 8).frame(height: compact ? 14 : 22)
        .background(color.opacity(compact ? 0 : 0.09), in: Capsule())
    }
}

struct FPMMenu: View {
    @ObservedObject var model: Model
    let runtime: Runtime

    var body: some View {
        let status = model.fpmStatus(runtime)
        Menu("PHP-FPM · " + status.state.rawValue) {
            ForEach(FPMAction.allCases) { action in
                Button(action.rawValue + " PHP " + runtime.id + " 的 FPM", systemImage: action.icon) {
                    model.controlFPM(action, in: runtime)
                }.disabled(model.busy || model.sheetOpen || !status.allows(action))
            }
            Divider()
            Button("修改监听端口…", systemImage: "pencil") { model.editPort(in: runtime) }
                .disabled(model.busy || model.sheetOpen || !status.canEditPort)
            Button("刷新服务状态", systemImage: "arrow.clockwise") { model.refreshFPM(force: true) }
                .disabled(model.busy || model.sheetOpen)
        }
    }
}

struct FPMBar: View {
    static let height: CGFloat = 52
    @ObservedObject var model: Model
    let runtime: Runtime
    @ViewState private var showingDetails = false

    var body: some View {
        GeometryReader { area in
            bar(compact: area.size.width < 670)
        }.frame(height: Self.height)
    }

    private func bar(compact: Bool) -> some View {
        let status = model.fpmStatus(runtime)
        let pending = model.fpmOperation.flatMap { $0.version == runtime.id ? $0.action : nil }
        let conflict = status.state == .stopped ? model.fpmStates.first { id, other in
            id != runtime.id && other.running && !Set(other.listeners).isDisjoint(with: status.listeners)
        }?.key : nil
        return HStack(spacing: compact ? 6 : 8) {
            HStack(spacing: 7) {
                if !compact {
                    Image(systemName: "server.rack").font(.system(size: 15)).foregroundStyle(Palette.tint)
                }
                Text("PHP-FPM").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Palette.ink)
            }.fixedSize()
            FPMIndicator(status: status, action: pending)
            if let conflict {
                let why = "PHP \(conflict) 正在使用 \(status.addresses)"
                Label(compact ? "PHP \(conflict) 占用" : why, systemImage: "exclamationmark.triangle")
                    .lineLimit(1).font(.system(size: 12)).foregroundStyle(FPMStatus.State.failed.color)
                    .help(why + "。请先停止该版本的 FPM，或修改进程池的监听地址。")
            } else if !status.addresses.isEmpty {
                ViewThatFits(in: .horizontal) {
                    if let pid = status.pid {
                        HStack(spacing: 7) {
                            Text(status.addresses)
                            Text("PID \(String(pid))").font(.system(size: 11, design: .monospaced))
                        }.fixedSize()
                    }
                    Text(status.addresses).lineLimit(1).truncationMode(.middle)
                }
                .font(.system(size: 12, design: .monospaced)).foregroundStyle(Palette.secondary)
                .help(status.addresses + (status.pid.map { "\nPID \($0)" } ?? ""))
            } else if !status.detail.isEmpty {
                Text(status.detail).lineLimit(1).font(.system(size: 12)).foregroundStyle(Palette.secondary)
                    .help(status.detail)
            }
            Button { showingDetails.toggle() } label: {
                Image(systemName: "info.circle").font(.system(size: 14)).foregroundStyle(Palette.secondary)
                    .frame(width: 20, height: 25).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("查看 PHP-FPM 服务详情")
                .help("查看服务详情和配置文件")
                .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
                    FPMDetails(runtime: runtime, status: status, conflict: conflict)
                }
            Spacer(minLength: 0)
            if status.state != .external && status.state != .unavailable && status.state != .unknown {
                HStack(spacing: 7) {
                    Button { model.editPort(in: runtime) } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "pencil").font(.system(size: 12, weight: .medium))
                            Text("端口").font(.system(size: 12, weight: .medium))
                        }
                        .frame(width: compact ? 53 : 60, height: 27)
                        .foregroundStyle(Palette.tint)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 7))
                        .overlay { RoundedRectangle(cornerRadius: 7).stroke(Palette.line) }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .disabled(!status.canEditPort || model.busy || model.sheetOpen)
                        .accessibilityLabel("修改 PHP \(runtime.id) 的 FPM 监听端口")
                        .help(status.state == .failed ? "请先停止异常服务再修改端口" : "修改 PHP-FPM 监听端口")
                    ForEach(FPMAction.allCases) { action in
                        control(action, enabled: !model.busy && !model.sheetOpen && status.allows(action))
                    }
                }.fixedSize()
            }
        }
        .padding(.horizontal, 23).frame(height: Self.height)
        .background(Palette.subtle)
        .overlay(alignment: .bottom) { Divider() }
    }

    private func control(_ action: FPMAction, enabled: Bool) -> some View {
        let color = action == .stop ? Palette.ink : Palette.tint
        return Button { model.controlFPM(action, in: runtime) } label: {
            HStack(spacing: 5) {
                Image(systemName: action.icon).font(.system(size: 10, weight: .semibold))
                Text(action.rawValue).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(enabled ? color : Palette.secondary)
            .frame(width: 61, height: 27)
            .background(enabled && action != .stop ? Palette.selected : Palette.card, in: RoundedRectangle(cornerRadius: 7))
            .overlay { RoundedRectangle(cornerRadius: 7).stroke(enabled && action != .stop ? Palette.tint.opacity(0.3) : Palette.line) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
        .accessibilityLabel(action.rawValue + " PHP " + runtime.id + " 的 FPM")
        .help(action.rawValue + " PHP " + runtime.id + " 的 FPM" + (action == .start ? "（仅本次登录会话）" : ""))
    }
}

private struct FPMDetails: View {
    let runtime: Runtime
    let status: FPMStatus
    let conflict: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("PHP \(runtime.id) · FPM").font(.headline)
                Spacer()
                FPMIndicator(status: status, action: nil)
            }
            if !status.detail.isEmpty { Text(status.detail).foregroundStyle(.secondary) }
            if let conflict {
                Text("监听地址已由 PHP \(conflict) 使用。请点服务栏的「端口」修改当前版本的监听端口，或先停用占用地址的版本。")
                    .foregroundStyle(FPMStatus.State.failed.color)
            }
            if let target = status.target {
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    if let pid = status.pid { field("主进程", "PID " + String(pid)) }
                    if !status.listeners.isEmpty { field(status.running ? "实际监听" : "配置监听", status.listeners.joined(separator: "\n")) }
                    if status.state != .external { field("服务标识", target.label) }
                    field("程序", target.executable.path)
                }.textSelection(.enabled)
                let pools = target.configuration().pools.filter { $0 != target.config }
                HStack(spacing: 12) {
                    Button("显示 php-fpm.conf", systemImage: "doc.text") {
                        NSWorkspace.shared.activateFileViewerSelecting([target.config])
                    }.disabled(!FileManager.default.fileExists(atPath: target.config.path))
                    if !pools.isEmpty {
                        Button("显示进程池配置", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting(pools)
                        }
                    }
                }
                Divider()
                Text("从这里启动的服务在本次登录期间运行，退出 App 后仍会运行。停止服务会中断该版本的请求，已有的登录启动设置保持不变。")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12)).frame(width: 354, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true).padding(18)
    }

    private func field(_ key: String, _ value: String) -> some View {
        GridRow(alignment: .top) {
            Text(key).foregroundStyle(.secondary).fixedSize()
            Text(value).font(.system(size: 11.5, design: .monospaced))
        }
    }
}
