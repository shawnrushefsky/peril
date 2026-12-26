import SwiftUI

public extension ClueTransitionStyle {
    /// Duration of the broadcast entrance animation (snappy ~0.46s for regular clues, ~0.60s for Daily Double).
    var animationDuration: Double {
        switch self {
        case .dailyDoubleBlast: return 0.60
        case .swirlZoom: return 0.52
        case .flip3DHorizontal, .flip3DVertical: return 0.48
        case .venetianBlinds, .diagonalSweep, .curtainSplit, .irisSpotlight: return 0.46
        case .tileZoom: return 0.44
        }
    }

    /// Normalized `(x, y)` anchor point of a `(categoryIndex, clueIndex)` tile on the 6x5 board.
    static func tileAnchor(categoryIndex: Int, clueIndex: Int, columnCount: Int = 6) -> UnitPoint {
        let cols = max(1, columnCount)
        let clampedCol = min(max(0, categoryIndex), cols - 1)
        let clampedRow = min(max(0, clueIndex), 4)
        let x = (CGFloat(clampedCol) + 0.5) / CGFloat(cols)
        // Category header strip occupies ~21% of the board grid height; 5 dollar rows share the remaining 79%.
        let y = 0.21 + 0.79 * ((CGFloat(clampedRow) + 0.5) / 5.0)
        return UnitPoint(x: x, y: y)
    }
}

// MARK: - Animatable Broadcast Mask Shapes

/// Expanding circular spotlight iris originating from the selected tile's anchor point.
struct IrisSpotlightShape: Shape {
    var progress: Double
    var center: UnitPoint

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(progress, 0.0), 1.0)
        let cx = rect.minX + rect.width * center.x
        let cy = rect.minY + rect.height * center.y
        let maxDx = max(cx - rect.minX, rect.maxX - cx)
        let maxDy = max(cy - rect.minY, rect.maxY - cy)
        let maxRadius = hypot(maxDx, maxDy) * 1.06
        let minRadius = min(rect.width, rect.height) * 0.05
        let radius = minRadius + (maxRadius - minRadius) * CGFloat(p)
        return Path(ellipseIn: CGRect(x: cx - radius, y: cy - radius, width: radius * 2, height: radius * 2))
    }
}

/// Center barn-door curtain split opening horizontally from center out to both edges.
struct CurtainSplitShape: Shape {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(progress, 0.0), 1.0)
        let revealedWidth = rect.width * CGFloat(p)
        let originX = rect.midX - revealedWidth * 0.5
        return Path(CGRect(x: originX, y: rect.minY, width: revealedWidth, height: rect.height))
    }
}

/// 45-degree diagonal broadcast wipe sweeping smoothly across the stage.
struct DiagonalSweepShape: Shape {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(progress, 0.0), 1.0)
        if p >= 0.999 {
            return Path(rect)
        }
        // Sweep line: x + y <= threshold, where threshold runs from 0 to (width + height)
        let threshold = (rect.width + rect.height) * CGFloat(p)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        if threshold <= rect.width {
            path.addLine(to: CGPoint(x: rect.minX + threshold, y: rect.minY))
        } else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            let rightY = min(rect.maxY, rect.minY + (threshold - rect.width))
            path.addLine(to: CGPoint(x: rect.maxX, y: rightY))
        }
        if threshold <= rect.height {
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + threshold))
        } else {
            let bottomX = min(rect.maxX, rect.minX + (threshold - rect.height))
            path.addLine(to: CGPoint(x: bottomX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}

/// Classic retro broadcast slatted horizontal venetian blinds opening in unison.
struct VenetianBlindsShape: Shape {
    var progress: Double
    var slatCount: Int = 6

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let p = min(max(progress, 0.0), 1.0)
        let count = max(1, slatCount)
        let slatHeight = rect.height / CGFloat(count)
        let openHeight = slatHeight * CGFloat(p) + 0.75
        var path = Path()
        for i in 0..<count {
            let midY = rect.minY + (CGFloat(i) + 0.5) * slatHeight
            let slatRect = CGRect(
                x: rect.minX,
                y: midY - openHeight * 0.5,
                width: rect.width,
                height: min(slatHeight + 1.0, openHeight)
            )
            path.addRect(slatRect)
        }
        return path
    }
}

// MARK: - Unified Clue Entrance AnimatableModifier

/// Applies an authentic Jeopardy!-style broadcast transition (zoom from tile, 3D flip, iris spotlight,
/// barn-door curtain split, diagonal sweep, venetian blinds, swirl-zoom, or Daily Double blast) as
/// `progress` animates from `0.0` → `1.0`.
public struct ClueTransitionRevealModifier: AnimatableModifier {
    public var style: ClueTransitionStyle
    public var tileAnchor: UnitPoint
    public var progress: Double

    public var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    public init(style: ClueTransitionStyle, tileAnchor: UnitPoint, progress: Double) {
        self.style = style
        self.tileAnchor = tileAnchor
        self.progress = progress
    }

    public func body(content: Content) -> some View {
        let p = min(max(progress, 0.0), 1.0)
        let inv = 1.0 - p
        let flashOpacity = sin(p * .pi)

        switch style {
        case .tileZoom:
            let s = 0.16 + 0.84 * p
            content
                .overlay(goldEdgeSheen(opacity: flashOpacity * 0.55))
                .scaleEffect(s, anchor: tileAnchor)
                .opacity(min(1.0, 0.25 + p * 1.4))

        case .flip3DHorizontal:
            let s = 0.22 + 0.78 * p
            let angle = -92.0 * inv
            content
                .overlay(goldEdgeSheen(opacity: flashOpacity * 0.45))
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: .center, perspective: 0.42)
                .scaleEffect(s, anchor: tileAnchor)
                .opacity(min(1.0, 0.18 + p * 1.5))

        case .flip3DVertical:
            let s = 0.24 + 0.76 * p
            let angle = 88.0 * inv
            content
                .overlay(goldEdgeSheen(opacity: flashOpacity * 0.45))
                .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), anchor: .center, perspective: 0.42)
                .scaleEffect(s, anchor: tileAnchor)
                .opacity(min(1.0, 0.18 + p * 1.5))

        case .irisSpotlight:
            content
                .mask(IrisSpotlightShape(progress: p, center: tileAnchor))
                .overlay(
                    IrisSpotlightShape(progress: p, center: tileAnchor)
                        .stroke(StudioPalette.goldBright.opacity(flashOpacity * 0.85), lineWidth: 5)
                        .shadow(color: StudioPalette.gold.opacity(flashOpacity * 0.8), radius: 14)
                        .allowsHitTesting(false)
                )

        case .curtainSplit:
            content
                .mask(CurtainSplitShape(progress: p))
                .overlay(
                    CurtainSplitShape(progress: p)
                        .stroke(StudioPalette.goldBright.opacity(flashOpacity * 0.8), lineWidth: 4)
                        .shadow(color: StudioPalette.gold.opacity(flashOpacity * 0.75), radius: 12)
                        .allowsHitTesting(false)
                )

        case .diagonalSweep:
            content
                .mask(DiagonalSweepShape(progress: p))
                .overlay(
                    DiagonalSweepShape(progress: p)
                        .stroke(StudioPalette.goldBright.opacity(flashOpacity * 0.85), lineWidth: 5)
                        .shadow(color: StudioPalette.gold.opacity(flashOpacity * 0.8), radius: 16)
                        .allowsHitTesting(false)
                )

        case .venetianBlinds:
            content
                .mask(VenetianBlindsShape(progress: p, slatCount: 6))
                .overlay(goldEdgeSheen(opacity: flashOpacity * 0.35))

        case .swirlZoom:
            let s = 0.14 + 0.86 * p
            let spin = -270.0 * inv
            content
                .overlay(goldEdgeSheen(opacity: flashOpacity * 0.55))
                .rotationEffect(.degrees(spin))
                .scaleEffect(s, anchor: tileAnchor)
                .opacity(min(1.0, 0.22 + p * 1.45))

        case .dailyDoubleBlast:
            let s = 0.12 + 0.88 * p
            let spin = -360.0 * inv
            let tilt = 32.0 * inv
            let strobe = max(0.0, sin(min(1.0, p * 1.35) * .pi))
            content
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(StudioPalette.goldBright.opacity(strobe * 0.36))
                        .allowsHitTesting(false)
                )
                .overlay(goldEdgeSheen(opacity: flashOpacity * 0.9))
                .rotationEffect(.degrees(spin))
                .rotation3DEffect(.degrees(tilt), axis: (x: 1, y: 0.5, z: 0), perspective: 0.45)
                .scaleEffect(s, anchor: tileAnchor)
                .opacity(min(1.0, 0.25 + p * 1.5))
        }
    }

    @ViewBuilder
    private func goldEdgeSheen(opacity: Double) -> some View {
        if opacity > 0.01 {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(StudioPalette.goldBright.opacity(opacity), lineWidth: 5)
                .shadow(color: StudioPalette.gold.opacity(opacity * 0.85), radius: 18)
                .allowsHitTesting(false)
        }
    }
}
