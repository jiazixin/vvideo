import SwiftUI
import UIKit

/// Pure polar lens mesh geometry ported from Telegram-iOS `GenerateMesh.swift` / `LegacyGlassView.swift`
/// to refract live video around a circular glass bevel via CoreAnimation mesh transforms.
nonisolated struct LensGlassMesh: Sendable {
    struct Point3D: Sendable {
        var x: CGFloat
        var y: CGFloat
        var z: CGFloat
    }

    struct Vertex: Sendable {
        var from: CGPoint
        var to: Point3D
    }

    struct Face: Sendable {
        var indices: (UInt32, UInt32, UInt32, UInt32)
        var w: (Float, Float, Float, Float)
    }

    let vertices: [Vertex]
    let faces: [Face]

    private static let bezierX1: CGFloat = 0.816137566137566
    private static let bezierY1: CGFloat = 0.20502645502645533
    private static let bezierX2: CGFloat = 0.5806878306878306
    private static let bezierY2: CGFloat = 0.873015873015873
    private static let displacementPoints: CGFloat = 20.0
    private static let maxEdgeDistance: CGFloat = 12.0
    private static let outerEdgeDistance: CGFloat = 2.0
    private static let insetPoints: CGFloat = -1.0
    private static let angularSteps = 48
    private static let radialSteps = 12

    static func circle(diameter: CGFloat) -> LensGlassMesh {
        let size = max(2.0, diameter)
        let radius = size * 0.5
        let edgeDistance = min(maxEdgeDistance, radius)
        let displacementUV = displacementPoints / size
        let insetOffset = insetPoints / size
        let usableNorm = (size - insetPoints * 2.0) / size

        let radialFactors = concentricFactors(count: radialSteps, outerBand: outerEdgeDistance, radius: radius)
        let outerToInner = radialFactors.reversed().filter { $0 > 0 }

        var vertices: [Vertex] = []
        var faces: [Face] = []

        func appendVertex(offsetX: CGFloat, offsetY: CGFloat, depth: CGFloat = 0) -> UInt32 {
            let worldX = radius + offsetX
            let worldY = radius + offsetY
            let distFromCenter = hypot(offsetX, offsetY)
            let distFromEdge = max(0, radius - distFromCenter)
            let weight = max(0, min(1, 1.0 - distFromEdge / max(0.001, edgeDistance)))

            var dispX: CGFloat = 0
            var dispY: CGFloat = 0
            if distFromCenter > 0.0001 && weight > 0 {
                let eased = bezierY(forX: weight)
                let edgeT = max(0, min(1, (outerEdgeDistance - distFromEdge) / outerEdgeDistance))
                let edgeBoost = 1.0 + edgeT * edgeT * (3.0 - 2.0 * edgeT) * 0.5
                let magnitude = eased * edgeBoost
                dispX = (-offsetX / distFromCenter) * magnitude
                dispY = (-offsetY / distFromCenter) * magnitude
            }

            let mappedU = insetOffset + (worldX / size) * usableNorm
            let mappedV = insetOffset + (worldY / size) * usableNorm
            let fromX = max(0, min(1, mappedU + dispX * displacementUV))
            let fromY = max(0, min(1, mappedV + dispY * displacementUV))
            let index = UInt32(vertices.count)
            vertices.append(
                Vertex(
                    from: CGPoint(x: fromX, y: fromY),
                    to: Point3D(x: mappedU, y: mappedV, z: depth)))
            return index
        }

        var rings: [[UInt32]] = []
        rings.reserveCapacity(outerToInner.count)
        for factor in outerToInner {
            let r = radius * factor
            var ring: [UInt32] = []
            ring.reserveCapacity(angularSteps)
            for step in 0..<angularSteps {
                let angle = (CGFloat(step) / CGFloat(angularSteps)) * (.pi * 2.0)
                ring.append(appendVertex(offsetX: r * cos(angle), offsetY: r * sin(angle)))
            }
            rings.append(ring)
        }

        for ringIndex in 0..<max(0, rings.count - 1) {
            let outer = rings[ringIndex]
            let inner = rings[ringIndex + 1]
            for step in 0..<angularSteps {
                let next = (step + 1) % angularSteps
                faces.append(
                    Face(indices: (outer[step], outer[next], inner[next], inner[step]), w: (0, 0, 0, 0)))
            }
        }

        if let innermost = rings.last, innermost.count >= 4 {
            let center = appendVertex(offsetX: 0, offsetY: 0, depth: -0.02)
            var step = 0
            while step < angularSteps {
                let mid = (step + 1) % angularSteps
                let end = (step + 2) % angularSteps
                faces.append(
                    Face(indices: (center, innermost[step], innermost[mid], innermost[end]), w: (0, 0, 0, 0)))
                step += 2
            }
        }

        return LensGlassMesh(vertices: vertices, faces: faces)
    }

    private static func concentricFactors(count: Int, outerBand: CGFloat, radius: CGFloat) -> [CGFloat] {
        guard count > 0, radius > 0 else { return [0, 1] }
        let bandNorm = max(0, min(1, outerBand / radius))
        let innerSegments = max(1, count - 1)
        let innerMax = max(0, 1.0 - bandNorm)
        var factors = (0...innerSegments).map { innerMax * CGFloat($0) / CGFloat(innerSegments) }
        if let last = factors.last, abs(last - 1.0) >= 1e-4 {
            factors.append(1.0)
        }
        return factors
    }

    private static func bezierY(forX x: CGFloat) -> CGFloat {
        func a(_ c1: CGFloat, _ c2: CGFloat) -> CGFloat { 1.0 - 3.0 * c2 + 3.0 * c1 }
        func b(_ c1: CGFloat, _ c2: CGFloat) -> CGFloat { 3.0 * c2 - 6.0 * c1 }
        func c(_ c1: CGFloat) -> CGFloat { 3.0 * c1 }
        func value(_ t: CGFloat, _ c1: CGFloat, _ c2: CGFloat) -> CGFloat {
            ((a(c1, c2) * t + b(c1, c2)) * t + c(c1)) * t
        }
        func slope(_ t: CGFloat, _ c1: CGFloat, _ c2: CGFloat) -> CGFloat {
            3.0 * a(c1, c2) * t * t + 2.0 * b(c1, c2) * t + c(c1)
        }
        var t = x
        for _ in 0..<4 {
            let s = slope(t, bezierX1, bezierX2)
            guard s != 0 else { break }
            t -= (value(t, bezierX1, bezierX2) - x) / s
        }
        let y = value(t, bezierY1, bezierY2)
        return y >= 0.997 ? 1.0 : y
    }
}

/// CoreAnimation runtime bridge for live backdrop blur and circular lens refraction on iOS 18–25.
@MainActor private enum CoreAnimationLens {
    private typealias FilterWithNameIMP = @convention(c) (AnyObject, Selector, NSString) -> NSObject?
    private typealias CreateMeshIMP =
        @convention(c) (
            AnyObject, Selector, UInt, UnsafeRawPointer, UInt, UnsafeRawPointer, NSString
        ) -> NSObject?

    private static let backdropLayerType: CALayer.Type? = NSClassFromString("CABackdropLayer") as? CALayer.Type
    private static let filterClass: NSObject? = NSClassFromString("CAFilter") as AnyObject as? NSObject
    private static let meshClass: NSObject? = NSClassFromString("CAMutableMeshTransform") as AnyObject as? NSObject
    private static var meshCache: [Int: NSObject] = [:]

    private static func method<T>(on object: NSObject, selector name: String) -> (T, Selector)? {
        let sel = NSSelectorFromString(name)
        guard let imp = object.method(for: sel) else { return nil }
        return (unsafeBitCast(imp, to: T.self), sel)
    }

    static func makeBackdropLayer() -> CALayer? {
        guard let layerType = backdropLayerType else { return nil }
        let layer = layerType.init()
        if layer.responds(to: NSSelectorFromString("setScale:")) {
            layer.setValue(1.0, forKey: "scale")
        }
        layer.rasterizationScale = 1.0
        return layer
    }

    static func makeGaussianBlur(radius: Double) -> NSObject? {
        guard let cls = filterClass,
            let (factory, sel): (FilterWithNameIMP, Selector) = method(on: cls, selector: "filterWithName:"),
            let filter = factory(cls, sel, "gaussianBlur")
        else { return nil }
        filter.setValue(NSNumber(value: radius), forKey: "inputRadius")
        return filter
    }

    static func circularMeshTransform(diameter: CGFloat) -> NSObject? {
        let key = Int((diameter * 2.0).rounded())
        if let cached = meshCache[key] { return cached }
        guard let cls = meshClass else { return nil }
        let createSelector = "meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:"
        guard let (create, createSel): (CreateMeshIMP, Selector) = method(on: cls, selector: createSelector) else {
            return nil
        }
        let geometry = LensGlassMesh.circle(diameter: diameter)
        guard !geometry.vertices.isEmpty, !geometry.faces.isEmpty else { return nil }
        // Pack into flat arrays to guarantee exact C struct ABI layout for CAMeshVertex (5 CGFloats)
        // and CAMeshFace (4 UInt32 indices + 4 Float weights).
        var vertexWords: [CGFloat] = []
        vertexWords.reserveCapacity(geometry.vertices.count * 5)
        for v in geometry.vertices {
            vertexWords.append(contentsOf: [v.from.x, v.from.y, v.to.x, v.to.y, v.to.z])
        }
        var faceWords: [UInt32] = []
        faceWords.reserveCapacity(geometry.faces.count * 8)
        for f in geometry.faces {
            faceWords.append(contentsOf: [
                f.indices.0, f.indices.1, f.indices.2, f.indices.3,
                f.w.0.bitPattern, f.w.1.bitPattern, f.w.2.bitPattern, f.w.3.bitPattern,
            ])
        }
        let object: NSObject? = vertexWords.withUnsafeBytes { vBuf in
            faceWords.withUnsafeBytes { fBuf in
                guard let vBase = vBuf.baseAddress, let fBase = fBuf.baseAddress else { return nil }
                return create(
                    cls, createSel, UInt(geometry.vertices.count), vBase, UInt(geometry.faces.count), fBase,
                    "none" as NSString)
            }
        }
        guard let object else { return nil }
        if object.responds(to: NSSelectorFromString("setSubdivisionSteps:")) {
            object.setValue(0, forKey: "subdivisionSteps")
        }
        if meshCache.count >= 16 { meshCache.removeAll(keepingCapacity: true) }
        meshCache[key] = object
        return object
    }
}

private final class NullActionLayerDelegate: NSObject, CALayerDelegate {
    func action(for layer: CALayer, forKey event: String) -> (any CAAction)? { NSNull() }
}

/// UIKit circular lens glass surface matching Telegram-iOS's iOS 18 clear video-control glass:
/// live `CABackdropLayer` + subtle 2 pt gaussian blur + `CAMutableMeshTransform` rim refraction
/// + asymmetric diagonal specular glass edge + outer-only halo shadow.
final class LensGlassOrbUIView: UIView {
    private static let shadowInset: CGFloat = 24.0
    private static var rimCache: [Int: UIImage] = [:]

    private let backdropContainer = UIView()
    private let backdropDelegate = NullActionLayerDelegate()
    private let backdropLayer: CALayer?
    private let rimImageView = UIImageView()
    private var lastDiameter: CGFloat = 0

    override init(frame: CGRect) {
        backdropLayer = CoreAnimationLens.makeBackdropLayer()
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        clipsToBounds = false

        backdropContainer.isUserInteractionEnabled = false
        backdropContainer.clipsToBounds = true
        backdropContainer.layer.cornerCurve = .circular
        addSubview(backdropContainer)

        if let backdropLayer {
            backdropLayer.delegate = backdropDelegate
            if let blur = CoreAnimationLens.makeGaussianBlur(radius: 2.0) {
                backdropLayer.filters = [blur]
            }
            backdropContainer.layer.addSublayer(backdropLayer)
        } else {
            let fallback = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterialLight))
            fallback.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            fallback.alpha = 0.55
            backdropContainer.addSubview(fallback)
        }

        rimImageView.isUserInteractionEnabled = false
        addSubview(rimImageView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let diameter = min(bounds.width, bounds.height)
        guard diameter > 1 else { return }
        let circleFrame = CGRect(
            x: (bounds.width - diameter) * 0.5, y: (bounds.height - diameter) * 0.5, width: diameter, height: diameter)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropContainer.frame = circleFrame
        backdropContainer.layer.cornerRadius = diameter * 0.5
        backdropLayer?.frame = backdropContainer.bounds
        if abs(diameter - lastDiameter) > 0.25 {
            lastDiameter = diameter
            if let backdropLayer, let mesh = CoreAnimationLens.circularMeshTransform(diameter: diameter) {
                backdropLayer.setValue(mesh, forKey: "meshTransform")
            }
            rimImageView.image = Self.rimImage(diameter: diameter)
        }
        rimImageView.frame = circleFrame.insetBy(dx: -Self.shadowInset, dy: -Self.shadowInset)
        CATransaction.commit()
    }

    private static func rimImage(diameter: CGFloat) -> UIImage {
        let key = Int((diameter * 2.0).rounded())
        if let cached = rimCache[key] { return cached }
        let inset = shadowInset
        let canvas = CGSize(width: diameter + inset * 2.0, height: diameter + inset * 2.0)
        let circleRect = CGRect(x: inset, y: inset, width: diameter, height: diameter)
        let image = UIGraphicsImageRenderer(size: canvas).image { renderer in
            let ctx = renderer.cgContext
            ctx.clear(CGRect(origin: .zero, size: canvas))

            // Outer-only soft halo (interior cut out with .copy so the glass lens stays luminous).
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.saveGState()
            let outerPath = UIBezierPath(ovalIn: circleRect.insetBy(dx: 0.25, dy: 0.25)).cgPath
            ctx.setShadow(offset: .zero, blur: 20.0, color: UIColor(white: 0.0, alpha: 0.14).cgColor)
            ctx.setFillColor(UIColor.black.cgColor)
            ctx.addPath(outerPath)
            ctx.fillPath()
            ctx.setBlendMode(.copy)
            ctx.setFillColor(UIColor.clear.cgColor)
            ctx.addPath(UIBezierPath(ovalIn: circleRect).cgPath)
            ctx.fillPath()
            ctx.restoreGState()
            ctx.endTransparencyLayer()

            // Clipped interior: light clear-glass tint, subtle upper sheen, and asymmetric diagonal specular rim.
            ctx.saveGState()
            ctx.addEllipse(in: circleRect)
            ctx.clip()

            ctx.setFillColor(UIColor(white: 0.0, alpha: 0.16).cgColor)
            ctx.fillEllipse(in: circleRect)

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let sheenColors =
                [
                    UIColor(white: 1.0, alpha: 0.18).cgColor,
                    UIColor(white: 1.0, alpha: 0.04).cgColor,
                    UIColor(white: 1.0, alpha: 0.0).cgColor,
                    UIColor(white: 1.0, alpha: 0.07).cgColor,
                ] as CFArray
            let sheenLocations: [CGFloat] = [0.0, 0.34, 0.65, 1.0]
            if let sheen = CGGradient(colorsSpace: colorSpace, colors: sheenColors, locations: sheenLocations) {
                ctx.drawLinearGradient(
                    sheen,
                    start: CGPoint(x: circleRect.midX, y: circleRect.minY),
                    end: CGPoint(x: circleRect.midX, y: circleRect.maxY),
                    options: [])
            }

            // Only the two bevels facing the diagonal light catch a reflection.
            ctx.addEllipse(in: circleRect)
            ctx.addEllipse(in: circleRect.insetBy(dx: 0.5, dy: 0.5))
            ctx.clip(using: .evenOdd)
            let rimColors = [0.26, 0.0, 0.0, 0.16].map { UIColor(white: 1, alpha: $0).cgColor }
            if let rim = CGGradient(
                colorsSpace: colorSpace, colors: rimColors as CFArray, locations: [0.15, 0.42, 0.58, 0.85])
            {
                ctx.drawLinearGradient(
                    rim, start: circleRect.origin, end: CGPoint(x: circleRect.maxX, y: circleRect.maxY),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            ctx.restoreGState()
        }
        if rimCache.count >= 16 { rimCache.removeAll(keepingCapacity: true) }
        rimCache[key] = image
        return image
    }
}

struct LegacyLensGlassOrb: UIViewRepresentable {
    func makeUIView(context: Context) -> LensGlassOrbUIView { LensGlassOrbUIView() }
    func updateUIView(_ uiView: LensGlassOrbUIView, context: Context) {}
}
