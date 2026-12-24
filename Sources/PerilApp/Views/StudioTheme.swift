import SwiftUI

/// Unified primetime broadcast design system shared across the TV Stage, Mac Host Console,
/// Host Casting Studio, and all modal sheets.
public enum StudioPalette {
    public static let stageDeep = Color(red: 0.015, green: 0.025, blue: 0.14)
    public static let stageMid = Color(red: 0.055, green: 0.105, blue: 0.42)
    public static let panelBg = Color(red: 0.045, green: 0.075, blue: 0.27)
    public static let panelBgElevated = Color(red: 0.07, green: 0.115, blue: 0.36)
    public static let boardBlueTop = Color(red: 0.04, green: 0.08, blue: 0.95)
    public static let boardBlueBottom = Color(red: 0.02, green: 0.05, blue: 0.68)
    public static let tileUsed = Color(red: 0.02, green: 0.03, blue: 0.26)
    public static let gold = Color(red: 1.0, green: 0.80, blue: 0.0)
    public static let goldBright = Color(red: 1.0, green: 0.91, blue: 0.45)
    public static let goldDeep = Color(red: 0.85, green: 0.58, blue: 0.0)
    public static let emerald = Color(red: 0.09, green: 0.84, blue: 0.49)
    public static let crimson = Color(red: 1.0, green: 0.28, blue: 0.34)
    public static let cyanGlow = Color(red: 0.18, green: 0.82, blue: 1.0)
    public static let softText = Color(red: 0.78, green: 0.85, blue: 0.98)

    public static var boardTileGradient: LinearGradient {
        LinearGradient(colors: [boardBlueTop, boardBlueBottom], startPoint: .top, endPoint: .bottom)
    }

    public static var goldGradient: LinearGradient {
        LinearGradient(colors: [goldBright, gold, goldDeep], startPoint: .top, endPoint: .bottom)
    }

    public static var panelGradient: LinearGradient {
        LinearGradient(
            colors: [panelBgElevated.opacity(0.86), panelBg.opacity(0.92)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}

/// Rich cobalt studio backdrop with subtle moving stage spotlight beams.
public struct StudioBackdrop: View {
    public var animated: Bool

    public init(animated: Bool = true) {
        self.animated = animated
    }

    public var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.03, green: 0.055, blue: 0.24), StudioPalette.stageDeep],
                startPoint: .top,
                endPoint: .bottom
            )

            if animated {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let x1 = 0.25 + 0.14 * sin(t * 0.28)
                    let x2 = 0.78 + 0.12 * cos(t * 0.23)
                    ZStack {
                        RadialGradient(
                            colors: [Color(red: 0.08, green: 0.18, blue: 0.78).opacity(0.42), .clear],
                            center: UnitPoint(x: x1, y: 0.08),
                            startRadius: 20,
                            endRadius: 520
                        )
                        RadialGradient(
                            colors: [StudioPalette.gold.opacity(0.10), .clear],
                            center: UnitPoint(x: x2, y: 0.12),
                            startRadius: 10,
                            endRadius: 420
                        )
                    }
                }
                .allowsHitTesting(false)
            } else {
                RadialGradient(
                    colors: [Color(red: 0.08, green: 0.16, blue: 0.65).opacity(0.45), .clear],
                    center: .top,
                    startRadius: 20,
                    endRadius: 540
                )
                .allowsHitTesting(false)
            }
        }
        .ignoresSafeArea()
    }
}

/// Broadcast glass card container matching the TV stage aesthetic.
public struct StudioCard<Content: View>: View {
    public let title: String?
    public let icon: String?
    public let accent: Color
    @ViewBuilder public let content: Content

    public init(
        _ title: String? = nil,
        icon: String? = nil,
        accent: Color = StudioPalette.gold,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.icon = icon
        self.accent = accent
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 6) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.caption.bold())
                            .foregroundStyle(accent)
                    }
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .tracking(1.4)
                        .foregroundStyle(accent.opacity(0.95))
                    Spacer()
                }
            }
            content
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(StudioPalette.panelGradient)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [accent.opacity(0.42), Color.white.opacity(0.10)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.2
                )
        )
        .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
    }
}

/// Pulsing live broadcast status beacon ("ON AIR", "LIVE", "BUZZERS OPEN").
public struct StudioBeaconPill: View {
    public let label: String
    public let color: Color
    public var pulsing: Bool = true
    @State private var pulse = false

    public init(_ label: String, color: Color, pulsing: Bool = true) {
        self.label = label
        self.color = color
        self.pulsing = pulsing
    }

    public var body: some View {
        HStack(spacing: 6) {
            ZStack {
                if pulsing {
                    Circle()
                        .fill(color.opacity(0.45))
                        .frame(width: 12, height: 12)
                        .scaleEffect(pulse ? 1.55 : 0.85)
                        .opacity(pulse ? 0.0 : 0.9)
                }
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(label)
                .font(.system(size: 11, weight: .black, design: .rounded))
                .tracking(1.2)
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.22), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.65), lineWidth: 1.2))
        .onAppear {
            guard pulsing else { return }
            withAnimation(.easeOut(duration: 1.25).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}

/// Brushed-gold primary studio CTA button style.
public struct StudioGoldButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .black, design: .rounded))
            .foregroundStyle(Color(red: 0.04, green: 0.06, blue: 0.24))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(StudioPalette.goldGradient)
                    .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1.0) : 0.35)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.white.opacity(0.55), lineWidth: 1)
            )
            .shadow(color: isEnabled ? StudioPalette.gold.opacity(0.38) : .clear, radius: 10, y: 2)
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Secondary cobalt-glass button style for studio controls.
public struct StudioGlassButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    public var accent: Color

    public init(accent: Color = StudioPalette.cyanGlow) {
        self.accent = accent
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .bold, design: .rounded))
            .foregroundStyle(.white.opacity(isEnabled ? 0.96 : 0.45))
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(accent.opacity(isEnabled ? 0.42 : 0.15), lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Animated rotating sunburst rays + expanding ring for the TV Daily Double splash!
public struct DailyDoubleBurstView: View {
    public init() {}

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = hypot(size.width, size.height) * 0.65
                let rays = 18
                let angleOffset = t * 0.35

                for i in 0..<rays {
                    let a0 = angleOffset + (Double(i) / Double(rays)) * 2.0 * .pi
                    let a1 = a0 + (.pi / Double(rays)) * 0.55
                    var path = Path()
                    path.move(to: center)
                    path.addLine(to: CGPoint(x: center.x + cos(a0) * radius, y: center.y + sin(a0) * radius))
                    path.addLine(to: CGPoint(x: center.x + cos(a1) * radius, y: center.y + sin(a1) * radius))
                    path.closeSubpath()
                    let isGoldRay = (i % 2 == 0)
                    ctx.fill(
                        path,
                        with: .color(isGoldRay ? StudioPalette.gold.opacity(0.14) : StudioPalette.cyanGlow.opacity(0.12))
                    )
                }

                // Expanding studio shockwave rings
                for ringIdx in 0..<2 {
                    let phase = (t * 0.55 + Double(ringIdx) * 0.5).truncatingRemainder(dividingBy: 1.0)
                    let r = max(20, radius * 0.72 * phase)
                    let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                    ctx.stroke(
                        Path(ellipseIn: rect),
                        with: .color(StudioPalette.gold.opacity((1.0 - phase) * 0.45)),
                        lineWidth: 3.5
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Festive native SwiftUI confetti rain for Game Over Champion celebrations on the TV stage!
public struct StudioConfettiView: View {
    private struct Particle {
        let seedX: Double
        let speed: Double
        let swayAmp: Double
        let swayFreq: Double
        let sizeW: Double
        let sizeH: Double
        let spinSpeed: Double
        let phase: Double
        let color: Color
    }

    private let particles: [Particle]

    public init(count: Int = 75) {
        let palette: [Color] = [
            StudioPalette.gold,
            StudioPalette.goldBright,
            StudioPalette.emerald,
            StudioPalette.cyanGlow,
            .white,
            Color(red: 1.0, green: 0.42, blue: 0.62)
        ]
        var list: [Particle] = []
        var rng: UInt64 = 0xCAFEBABE12345678
        func nextUnit() -> Double {
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            return Double((rng >> 33) & 0x7FFFFFFF) / Double(0x7FFFFFFF)
        }
        for i in 0..<count {
            list.append(Particle(
                seedX: nextUnit(),
                speed: 0.14 + nextUnit() * 0.22,
                swayAmp: 14 + nextUnit() * 28,
                swayFreq: 1.2 + nextUnit() * 2.2,
                sizeW: 7 + nextUnit() * 8,
                sizeH: 4 + nextUnit() * 5,
                spinSpeed: 2.0 + nextUnit() * 5.0,
                phase: nextUnit() * 10.0,
                color: palette[i % palette.count]
            ))
        }
        self.particles = list
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            Canvas { ctx, size in
                for p in particles {
                    let yNorm = ((t * p.speed + p.phase).truncatingRemainder(dividingBy: 1.25)) - 0.12
                    let x = p.seedX * size.width + sin(t * p.swayFreq + p.phase) * p.swayAmp
                    let y = yNorm * size.height
                    let angle = Angle(radians: t * p.spinSpeed + p.phase)
                    let flip = 0.35 + 0.65 * abs(cos(t * p.spinSpeed * 0.7 + p.phase))

                    var copy = ctx
                    copy.translateBy(x: x, y: y)
                    copy.rotate(by: angle)
                    let rect = CGRect(x: -p.sizeW / 2, y: -(p.sizeH * flip) / 2, width: p.sizeW, height: p.sizeH * flip)
                    copy.fill(Path(roundedRect: rect, cornerRadius: 1.5), with: .color(p.color.opacity(0.92)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
