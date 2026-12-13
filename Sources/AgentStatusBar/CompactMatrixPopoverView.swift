import AppKit
import SwiftUI

/// Finalized Hover Menu Variant 1: Compact Matrix (3-row table anchored under the B3 bar).
struct CompactMatrixPopoverView: View {
    let store: ProviderStore
    let onDismiss: () -> Void
    var onHideTemporarily: () -> Void = {}

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0)) { context in
            let now = context.date
            VStack(alignment: .leading, spacing: 8) {
                // Column headers (matched horizontal padding with MatrixRowView)
                HStack(spacing: 10) {
                    Text("AGENT")
                        .frame(width: 82, alignment: .leading)
                    Text("5H WINDOW")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("WEEKLY")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("STATUS")
                        .frame(width: 66, alignment: .trailing)
                }
                .padding(.horizontal, 6)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.45))

                Divider()
                    .overlay(Color.white.opacity(0.10))

                // Provider rows
                VStack(spacing: 8) {
                    ForEach(store.snapshots) { snap in
                        MatrixRowView(snapshot: snap, now: now) {
                            store.activateOrMarkRead(provider: snap.provider)
                            onDismiss()
                        }
                    }
                }

                Divider()
                    .overlay(Color.white.opacity(0.10))

                // Footer
                HStack(spacing: 10) {
                    Text(syncLabel(now: now))
                        .lineLimit(1)
                        .foregroundStyle(Color.white.opacity(0.45))
                    Spacer()
                    if store.hasUnread {
                        Button("mark read") {
                            store.markAllRead()
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.white.opacity(0.65))
                    }
                    Button("every \(store.formattedRefreshInterval)") {
                        store.cycleRefreshInterval()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .help("Click to cycle refresh interval (30s / 60s / 90s / 2m / 5m)")

                    Button(store.isRefreshing ? "syncing…" : "↻") {
                        Task { await store.refreshQuotas() }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white.opacity(0.65))
                    .disabled(store.isRefreshing)

                    Button("hide 15s") {
                        onHideTemporarily()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white.opacity(0.55))
                    .help("Hide the status bar for 15 seconds")

                    Button("quit") {
                        NSApplication.shared.terminate(nil)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.white.opacity(0.45))
                }
                .font(.system(size: 10, design: .monospaced))
            }
            .padding(12)
            .frame(width: 404)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(red: 0x12 / 255.0, green: 0x12 / 255.0, blue: 0x15 / 255.0).opacity(0.96))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.11), lineWidth: 1)
                    )
            )
        }
    }

    private func syncLabel(now: Date) -> String {
        if let err = store.lastFetchError {
            return "err: \(err.prefix(24))"
        }
        guard let last = store.lastQuotaSync else { return "syncing…" }
        let secs = max(0, Int(now.timeIntervalSince(last)))
        if secs < 60 { return "synced \(secs)s ago" }
        return "synced \(secs / 60)m ago"
    }
}

private struct MatrixRowView: View {
    let snapshot: ProviderSnapshot
    let now: Date
    let onTap: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                ProviderIconView(provider: snapshot.provider, size: 13)
                Text(snapshot.provider.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
            }
            .frame(width: 82, alignment: .leading)

            QuotaCellView(
                window: snapshot.fiveHour,
                provider: snapshot.provider,
                barOpacity: 1.0,
                now: now
            )
            .frame(maxWidth: .infinity)

            QuotaCellView(
                window: snapshot.weekly,
                provider: snapshot.provider,
                barOpacity: 0.60,
                now: now
            )
            .frame(maxWidth: .infinity)

            statusView
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .frame(width: 66, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovered ? Color.white.opacity(0.06) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: onTap)
    }

    @ViewBuilder
    private var statusView: some View {
        switch snapshot.runState {
        case .running(let startedAt, _):
            let s = max(0, Int(now.timeIntervalSince(startedAt)))
            Text(String(format: "● %d:%02d", s / 60, s % 60))
                .foregroundStyle(Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0))
        case .waitingApproval(let startedAt, _):
            let s = max(0, Int(now.timeIntervalSince(startedAt)))
            Text(String(format: "● %d:%02d", s / 60, s % 60))
                .foregroundStyle(Color(red: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0))
        case .finishedUnread:
            Text("● done")
                .foregroundStyle(Color(red: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0))
        case .idle:
            Text("idle")
                .foregroundStyle(Color.white.opacity(0.32))
        }
    }
}

private struct QuotaCellView: View {
    let window: QuotaWindow?
    let provider: AgentProvider
    let barOpacity: Double
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                if let pct = window?.remainingPercent {
                    Text("\(pct)%")
                        .foregroundStyle(Color.white.opacity(0.92))
                } else {
                    Text("—")
                        .foregroundStyle(Color.white.opacity(0.35))
                }
                Spacer(minLength: 2)
                if let reset = window?.formattedReset(from: now) {
                    Text(reset)
                        .foregroundStyle(Color.white.opacity(0.45))
                }
            }
            .font(.system(size: 10.5, design: .monospaced))
            .monospacedDigit()

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.12))
                    if let pct = window?.remainingPercent {
                        Capsule()
                            .fill(provider.barColor(for: pct).opacity(barOpacity))
                            .frame(width: max(2, geo.size.width * CGFloat(pct) / 100.0))
                    }
                }
            }
            .frame(height: 3.5)
        }
    }
}
