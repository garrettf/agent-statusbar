import SwiftUI

extension AgentProvider {
    var brandColor: Color {
        switch self {
        case .claude: Color(red: 0xD9 / 255.0, green: 0x77 / 255.0, blue: 0x57 / 255.0) // #D97757
        case .codex:  Color(red: 0x53 / 255.0, green: 0x62 / 255.0, blue: 0xF6 / 255.0) // #5362F6
        case .gemini: Color(red: 0x42 / 255.0, green: 0x85 / 255.0, blue: 0xF4 / 255.0) // #4285F4
        }
    }

    func barColor(for remainingPercent: Int) -> Color {
        if remainingPercent <= 20 {
            return Color(red: 0xF8 / 255.0, green: 0x71 / 255.0, blue: 0x71 / 255.0)
        }
        if remainingPercent <= 40 {
            return Color(red: 0xFB / 255.0, green: 0xBF / 255.0, blue: 0x24 / 255.0)
        }
        return brandColor
    }
}

struct ProviderIconView: View {
    let provider: AgentProvider
    var size: CGFloat = 13

    var body: some View {
        switch provider {
        case .claude:
            ClaudeStarburstIcon(color: provider.brandColor)
                .frame(width: size, height: size)
        case .codex:
            CodexPromptIcon(color: provider.brandColor)
                .frame(width: size, height: size)
        case .gemini:
            GeminiStarIcon(color: provider.brandColor)
                .frame(width: size, height: size)
        }
    }
}

private struct ClaudeStarburstIcon: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = min(size.width, size.height) * 0.44
            let stroke = StrokeStyle(lineWidth: max(1.3, size.width * 0.11), lineCap: .round)

            for i in 0..<6 {
                let angle = Double(i) * (.pi / 6.0)
                let dx = CGFloat(cos(angle)) * radius
                let dy = CGFloat(sin(angle)) * radius
                var path = Path()
                path.move(to: CGPoint(x: center.x - dx, y: center.y - dy))
                path.addLine(to: CGPoint(x: center.x + dx, y: center.y + dy))
                ctx.stroke(path, with: .color(color), style: stroke)
            }
        }
    }
}

private struct CodexPromptIcon: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let rect = CGRect(
                x: size.width * 0.08,
                y: size.height * 0.12,
                width: size.width * 0.84,
                height: size.height * 0.76
            )
            let blob = Path(roundedRect: rect, cornerRadius: size.width * 0.25)
            ctx.fill(blob, with: .color(color))

            // >_ prompt cutout in dark ink
            var chevron = Path()
            chevron.move(to: CGPoint(x: size.width * 0.30, y: size.height * 0.37))
            chevron.addLine(to: CGPoint(x: size.width * 0.47, y: size.height * 0.50))
            chevron.addLine(to: CGPoint(x: size.width * 0.30, y: size.height * 0.63))

            var underscore = Path()
            underscore.move(to: CGPoint(x: size.width * 0.54, y: size.height * 0.63))
            underscore.addLine(to: CGPoint(x: size.width * 0.72, y: size.height * 0.63))

            let stroke = StrokeStyle(lineWidth: max(1.2, size.width * 0.10), lineCap: .round, lineJoin: .round)
            let ink = Color(red: 0x0B / 255.0, green: 0x0B / 255.0, blue: 0x0C / 255.0)
            ctx.stroke(chevron, with: .color(ink), style: stroke)
            ctx.stroke(underscore, with: .color(ink), style: stroke)
        }
    }
}

private struct GeminiStarIcon: View {
    let color: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let cx = w * 0.5
            let cy = h * 0.5
            var path = Path()
            path.move(to: CGPoint(x: cx, y: h * 0.06))
            path.addQuadCurve(to: CGPoint(x: w * 0.94, y: cy), control: CGPoint(x: cx, y: cy))
            path.addQuadCurve(to: CGPoint(x: cx, y: h * 0.94), control: CGPoint(x: cx, y: cy))
            path.addQuadCurve(to: CGPoint(x: w * 0.06, y: cy), control: CGPoint(x: cx, y: cy))
            path.addQuadCurve(to: CGPoint(x: cx, y: h * 0.06), control: CGPoint(x: cx, y: cy))
            path.closeSubpath()
            ctx.fill(path, with: .color(color))
        }
    }
}
