import SwiftUI

/// Smoothly morphs between a rounded play triangle (`progress = 0`) and two rounded pause bars (`progress = 1`),
/// matching Telegram's video player center button transition.
struct PlayPauseGlyph: Shape {
    /// `0` draws the play triangle; `1` draws the pause bars.
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let t = max(0, min(1, progress))
        let scale = min(rect.width, rect.height)
        guard scale > 0 else { return Path() }

        let center = CGPoint(x: rect.midX + scale * 0.055 * (1 - t), y: rect.midY)
        let angle = (1 - t) * (.pi * 0.5)
        let cosA = cos(angle)
        let sinA = sin(angle)

        func lerp(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        func transform(_ p: CGPoint) -> CGPoint {
            let sx = p.x * scale
            let sy = p.y * scale
            return CGPoint(
                x: center.x + sx * cosA - sy * sinA,
                y: center.y + sx * sinA + sy * cosA)
        }

        // At t = 0 the two halves meet flush with a tiny centerline overlap to avoid anti-aliasing seams,
        // forming an upward-pointing triangle that rotates +90 degrees into a right-pointing play glyph.
        let seam = 0.012 * (1 - t)
        let leftPlay = [
            CGPoint(x: -0.004, y: -0.42),
            CGPoint(x: seam, y: -0.42),
            CGPoint(x: seam, y: 0.40),
            CGPoint(x: -0.43, y: 0.40),
        ]
        let leftPause = [
            CGPoint(x: -0.35, y: -0.41),
            CGPoint(x: -0.10, y: -0.41),
            CGPoint(x: -0.10, y: 0.41),
            CGPoint(x: -0.35, y: 0.41),
        ]

        let rightPlay = [
            CGPoint(x: -seam, y: -0.42),
            CGPoint(x: 0.004, y: -0.42),
            CGPoint(x: 0.43, y: 0.40),
            CGPoint(x: -seam, y: 0.40),
        ]
        let rightPause = [
            CGPoint(x: 0.10, y: -0.41),
            CGPoint(x: 0.35, y: -0.41),
            CGPoint(x: 0.35, y: 0.41),
            CGPoint(x: 0.10, y: 0.41),
        ]

        let leftPoints = zip(leftPlay, leftPause).map { transform(lerp($0, $1)) }
        let rightPoints = zip(rightPlay, rightPause).map { transform(lerp($0, $1)) }
        let outerRadius = scale * (0.065 + 0.015 * t)
        let innerRadius = scale * 0.08 * t

        var path = Path()
        addRoundedPolygon(
            leftPoints, radii: [outerRadius, innerRadius, innerRadius, outerRadius], to: &path)
        addRoundedPolygon(
            rightPoints, radii: [innerRadius, outerRadius, outerRadius, innerRadius], to: &path)
        return path
    }

    private func addRoundedPolygon(_ points: [CGPoint], radii: [CGFloat], to path: inout Path) {
        let count = points.count
        guard count >= 3, radii.count == count else { return }

        func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: (a.x + b.x) * 0.5, y: (a.y + b.y) * 0.5)
        }

        let start = midpoint(points[count - 1], points[0])
        path.move(to: start)
        for index in 0..<count {
            let current = points[index]
            let prev = points[(index - 1 + count) % count]
            let next = points[(index + 1) % count]
            let legA = hypot(current.x - prev.x, current.y - prev.y)
            let legB = hypot(next.x - current.x, next.y - current.y)
            let clamped = min(radii[index], legA * 0.45, legB * 0.45)
            if clamped > 0.25 {
                path.addArc(tangent1End: current, tangent2End: next, radius: clamped)
            } else {
                path.addLine(to: current)
            }
        }
        path.closeSubpath()
    }
}
