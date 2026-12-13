import SwiftUI

/// Finalized Variant B3: Brand-colored vector icons + status dot + dual brand-tinted hairline bars
/// + inline 5h % & reset (or live ticking runtime when running).
struct StatusBarView: View {
    let store: ProviderStore

    private var hasRunningAgent: Bool {
        store.snapshots.contains {
            if case .running = $0.runState { return true }
            if case .waitingApproval = $0.runState { return true }
            return false
        }
    }

    var body: some View {
        Group {
            if hasRunningAgent {
                TimelineView(.periodic(from: .now, by: 1.0)) { context in
                    barContent(now: context.date)
                }
            } else {
                barContent(now: .now)
            }
        }
    }

    private var isDimmedOnExternalOLED: Bool {
        store.isExternalOLED && !store.isPopoverVisible && !store.isBarHovered
    }

    @ViewBuilder
    private func barContent(now: Date) -> some View {
        let items = store.visibleBarSnapshots
        if items.isEmpty {
            Color.clear.frame(width: 1, height: 1)
        } else {
            HStack(spacing: 10) {
                ForEach(items) { snap in
                    ProviderClusterView(snapshot: snap, now: now)
                }
            }
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(Color(red: 0x0B / 255.0, green: 0x0B / 255.0, blue: 0x0C / 255.0).opacity(isDimmedOnExternalOLED ? 0.90 : 0.85))
                    .overlay(
                        Capsule()
                            .strokeBorder(Color.white.opacity(isDimmedOnExternalOLED ? 0.08 : 0.10), lineWidth: 0.75)
                    )
            )
            .opacity(isDimmedOnExternalOLED ? 0.65 : 1.0)
            .animation(.easeInOut(duration: 0.15), value: isDimmedOnExternalOLED)
        }
    }
}

private struct ProviderClusterView: View {
    let snapshot: ProviderSnapshot
    let now: Date

    var body: some View {
        HStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                if case .finishedUnread = snapshot.runState {
                    PulsingProviderIcon(provider: snapshot.provider, size: 13)
                        .frame(width: 14, height: 14)
                } else {
                    ProviderIconView(provider: snapshot.provider, size: 13)
                        .frame(width: 14, height: 14)
                }

                statusDot
                    .offset(x: 2, y: -2)
            }

            VStack(spacing: 2) {
                MiniQuotaBar(
                    percent: snapshot.fiveHour?.remainingPercent,
                    fill: snapshot.fiveHour.map { snapshot.provider.barColor(for: $0.remainingPercent) } ?? .gray,
                    opacity: 1.0
                )
                MiniQuotaBar(
                    percent: snapshot.weekly?.remainingPercent,
                    fill: snapshot.weekly.map { snapshot.provider.barColor(for: $0.remainingPercent) } ?? .gray,
                    opacity: 0.55
                )
            }
            .frame(width: 24)

            rightReadout
                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private var statusDot: some View {
        switch snapshot.runState {
        case .running:
            PulsingDot(color: Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0))
        case .waitingApproval:
            PulsingDot(color: Color(red: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0))
        case .finishedUnread:
            Circle()
                .fill(Color(red: 0x38 / 255.0, green: 0xBD / 255.0, blue: 0xF8 / 255.0))
                .frame(width: 5.5, height: 5.5)
                .overlay(Circle().stroke(Color.black, lineWidth: 1))
        case .idle:
            EmptyView()
        }
    }

    @ViewBuilder
    private var rightReadout: some View {
        switch snapshot.runState {
        case .running(let startedAt, _), .waitingApproval(let startedAt, _):
            Text(formatRuntime(now.timeIntervalSince(startedAt)))
                .foregroundStyle(Color(red: 0x34 / 255.0, green: 0xD3 / 255.0, blue: 0x99 / 255.0))
        case .idle, .finishedUnread:
            HStack(spacing: 3) {
                if let pct = snapshot.fiveHour?.remainingPercent {
                    Text("\(pct)%")
                        .foregroundStyle(Color.white.opacity(0.90))
                } else {
                    Text("—")
                        .foregroundStyle(Color.white.opacity(0.45))
                }
                if let reset = snapshot.fiveHour?.formattedReset(from: now) {
                    Text(reset)
                        .foregroundStyle(Color.white.opacity(0.45))
                }
            }
        }
    }

    private func formatRuntime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct MiniQuotaBar: View {
    let percent: Int?
    let fill: Color
    let opacity: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.14))
                if let percent {
                    Capsule()
                        .fill(fill.opacity(opacity))
                        .frame(width: max(2, geo.size.width * CGFloat(percent) / 100.0))
                }
            }
        }
        .frame(height: 3)
    }
}

private struct PulsingProviderIcon: View {
    let provider: AgentProvider
    let size: CGFloat
    @State private var glowing = false

    var body: some View {
        ProviderIconView(provider: provider, size: size)
            .scaleEffect(glowing ? 1.16 : 0.88)
            .opacity(glowing ? 1.0 : 0.42)
            .shadow(color: provider.brandColor.opacity(glowing ? 0.85 : 0.0), radius: glowing ? 4 : 0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                    glowing = true
                }
            }
    }
}

private struct PulsingDot: View {
    let color: Color
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 5.5, height: 5.5)
            .overlay(Circle().stroke(Color.black, lineWidth: 1))
            .opacity(dim ? 0.35 : 1.0)
            .scaleEffect(dim ? 0.85 : 1.0)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                    dim = true
                }
            }
    }
}
