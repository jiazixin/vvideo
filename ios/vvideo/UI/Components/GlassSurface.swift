import SwiftUI

extension View {
    /// A shaped material with a directional reflection that remains visible over moving video.
    func glassSurface<S: InsettableShape>(_ shape: S, tint: Color = .clear, shadow: CGFloat = 0) -> some View {
        background {
            let surface = shape.fill(.ultraThinMaterial)
                .overlay { shape.fill(tint) }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            stops: [
                                .init(color: .white.opacity(0.26), location: 0.15),
                                .init(color: .white.opacity(0), location: 0.42),
                                .init(color: .primary.opacity(0), location: 0.58),
                                .init(color: .primary.opacity(0.16), location: 0.85),
                            ],
                            startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.5)
                }
                .allowsHitTesting(false)
            if shadow > 0 {
                surface.shadow(color: .black.opacity(0.20), radius: shadow, y: shadow * 0.5)
            } else {
                surface
            }
        }.contentShape(shape)
    }
}
