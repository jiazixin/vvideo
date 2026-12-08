import MediaEngine
import SwiftUI

struct AssetImage: View {
    let asset: ImageAsset?
    let fallbackID: Int64?
    let pixels: Int
    var fit = false
    let images: ImageStore
    let connection: ServerConnection
    var onFailure: ((any Error) -> Void)?
    @State private var image: UIImage?
    private struct Key: Hashable {
        let asset: ImageAsset?
        let pixels: Int
        let origin: URL
    }
    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
            } else if let fallbackID {
                let hue = 0.53 + Double(UInt64(bitPattern: fallbackID) % 13) / 120
                LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.32, brightness: 0.89).opacity(0.50),
                        .indigo.opacity(0.30), LibraryPalette.surface,
                    ], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "folder.fill").font(.largeTitle)
                    .foregroundStyle(
                        .linearGradient(
                            colors: [.white.opacity(0.94), LibraryPalette.accent.opacity(0.78)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .shadow(color: .indigo.opacity(0.25), radius: 5, y: 3)
            } else {
                Color.secondary.opacity(0.15)
            }
        }
        .task(id: Key(asset: asset, pixels: pixels, origin: connection.origin)) {
            image = nil
            guard let asset else { return }
            do {
                let value = try await images.image(asset, pixels: pixels, connection: connection)
                try Task.checkCancellation()
                image = value
            } catch { if !Task.isCancelled { onFailure?(error) } }
        }
        .accessibilityHidden(true)
    }
}
