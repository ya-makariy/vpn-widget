import SwiftUI
import VPNWidgetCore

/// One VPN in the panel: name and state, the action, and the details while up.
struct ProfileRowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    var row: ProfileRowState
    var namespace: Namespace.ID

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                ClientKindBadge(kind: row.kind)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.displayName)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    stateLine
                }
                Spacer(minLength: 6)
                actions
            }
            if row.phase.isUp {
                ProfileDetailsView(row: row)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if let pin = row.untrustedCertificate {
                HStack(spacing: 6) {
                    Image(systemName: "lock.trianglebadge.exclamationmark").foregroundStyle(.orange)
                    Text("Certificate not trusted: \(pin)")
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Trust…") { model.trustCertificate(row.id) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                }
                .font(.caption2)
            }
            if let error = row.lastError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(error).lineLimit(2)
                    Spacer()
                    Button("Retry") { model.reconnect(row.id) }
                        .buttonStyle(.plain)
                        .foregroundStyle(.tint)
                    Button("Dismiss", systemImage: "xmark") { model.dismissFailure(row.id) }
                        .buttonStyle(.plain)
                        .labelStyle(.iconOnly)
                        .foregroundStyle(.secondary)
                }
                .font(.caption2)
            }
            if row.phase == .waitingForSignIn {
                HStack(spacing: 6) {
                    Text(row.clientHint ?? "Finish signing in in \(row.kind.displayName).")
                    if row.signInURL != nil {
                        Spacer()
                        Button("Open page") { model.openSignInPage(row.id) }
                            .buttonStyle(.plain)
                            .foregroundStyle(.tint)
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: Metrics.rowMinHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .rowGlass(tint: StateStyle.tint(row.phase), id: row.id, in: namespace)
        .animation(.snappy, value: row.phase)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(row.displayName), \(row.phase.label)")
    }

    private var stateLine: some View {
        HStack(spacing: 5) {
            if row.phase.isTransitioning {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(StateStyle.color(row.phase)).frame(width: 7, height: 7)
            }
            Text(row.phase.label)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    @ViewBuilder
    private var actions: some View {
        let busy = model.busy.contains(row.id)
        HStack(spacing: 4) {
            if row.phase.canDisconnect {
                Button("Disconnect") { model.disconnect(row.id) }
                    .buttonStyle(.glass)
                    .disabled(busy)
            } else if row.phase.canConnect {
                Button("Connect") { model.connect(row.id) }
                    .buttonStyle(.glassProminent)
                    .disabled(busy)
            }
            // The log is wanted most when a tunnel is down, so own tunnels
            // keep the menu in every state.
            if row.phase.canDisconnect || row.isOwnTunnel {
                Menu {
                    if row.phase.canDisconnect {
                        Button("Reconnect") { model.reconnect(row.id) }
                    }
                    if row.canDismissFailure {
                        Button("Dismiss Error") { model.dismissFailure(row.id) }
                    }
                    if row.isOwnTunnel {
                        Button("Show Log") { TunnelLogOpener.open(row.id, with: openWindow) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .frame(width: 28, height: 20)
                        .contentShape(.rect)
                }
                // The glass button style leaves a menu with an image for a label a
                // flat sliver that reads as disabled, so the glass is put on here.
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 6))
                .accessibilityLabel("More actions")
            }
        }
        .controlSize(.small)
    }
}

/// Traffic, reachability and the interface, while the tunnel is up.
struct ProfileDetailsView: View {
    @Environment(AppModel.self) private var model
    var row: ProfileRowState

    /// Shared networks this tunnel reaches through its stand-in ranges.
    private var standIns: [(network: String, fake: String)] {
        guard let name = TunnelConfig.name(fromProfileID: row.id) else { return [] }
        return model.sharedNetworks.compactMap { shared in
            guard shared.holder != name, let fake = shared.members.first(where: { $0.tunnel == name })?.fake else { return nil }
            return (shared.network, fake)
        }
    }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
            GridRow {
                if let t = row.traffic {
                    Label(Format.bytes(t.bytesIn), systemImage: "arrow.down")
                    Label(Format.bytes(t.bytesOut), systemImage: "arrow.up")
                } else {
                    Text("No traffic counters").gridCellColumns(2)
                }
            }
            if row.hasCheck {
                GridRow {
                    checkLine.gridCellColumns(2)
                }
            }
            if row.interfaceName != nil || row.connectedSince != nil {
                GridRow {
                    if let since = row.connectedSince {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            Label("up \(Format.uptime(since: since, now: context.date))", systemImage: "clock")
                        }
                    }
                    if let name = row.interfaceName {
                        Label(name, systemImage: "cable.connector")
                    }
                }
            }
            ForEach(standIns, id: \.network) { item in
                GridRow {
                    Label("\(item.network) → \(item.fake)", systemImage: "arrow.triangle.branch")
                        .help("Another tunnel has \(item.network); this one reaches its hosts there through \(item.fake)")
                        .gridCellColumns(2)
                }
            }
        }
        .font(.caption.monospacedDigit())
        .foregroundStyle(.secondary)
        .labelStyle(.titleAndIcon)
        .padding(.leading, 34)
    }

    @ViewBuilder
    private var checkLine: some View {
        switch row.phase {
        case .connectedNotAnswering:
            Label(row.checkDescription, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
        case .rechecking:
            Label(row.checkDescription, systemImage: "arrow.trianglehead.2.clockwise")
                .symbolEffect(.rotate, options: .repeat(.continuous))
                .foregroundStyle(.orange)
        default:
            if let status = row.httpStatus {
                Label("HTTP \(status) · \(Format.milliseconds(row.latencyMS)) / \(Format.milliseconds(row.totalMS))", systemImage: "checkmark.circle")
            } else {
                Label("Checking…", systemImage: "ellipsis.circle")
            }
        }
    }
}
