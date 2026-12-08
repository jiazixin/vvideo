import MediaEngine
import SwiftUI

struct DirectoryCard: View {
    let folder: Folder
    var online: Bool?
    var stacked: Bool = false
    let images: ImageStore
    let connection: ServerConnection
    @Environment(\.displayScale) private var scale
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: stacked ? 9 : 6) {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geometry in
                    AssetImage(
                        asset: .cover(folder), fallbackID: folder.id, pixels: Int(geometry.size.width * scale),
                        images: images, connection: connection
                    )
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                }
            }
            .background(LibraryPalette.surface)
            .saturation(online == false ? 0.3 : 1)
            .overlay { if online == false { Color.black.opacity(0.23) } }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(
                    .linearGradient(
                        colors: [.white.opacity(0.4), .white.opacity(0.10)], startPoint: .topLeading,
                        endPoint: .bottomTrailing), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.13), radius: stacked ? 10 : 4, y: stacked ? 6 : 2)
            .overlay(alignment: .topTrailing) {
                if online == false {
                    Text("离线").font(.caption2.bold()).foregroundStyle(LibraryPalette.offline)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .glassSurface(Capsule(), tint: .orange.opacity(0.18)).padding(8)
                }
            }
            .padding(.top, stacked ? 10 : 0)
            .background(alignment: .top) {
                if stacked {
                    ZStack(alignment: .top) {
                        backplate(inset: 14, opacity: 0.45)
                        backplate(inset: 7, opacity: 0.78).padding(.top, 5)
                    }
                }
            }
            Text(folder.name).font(stacked ? .subheadline.weight(.semibold) : .headline)
                .lineLimit(2, reservesSpace: true)
            if let online {
                HStack(spacing: 5) {
                    Circle().fill(online ? .green : .orange).frame(width: 6, height: 6)
                    if online { Text("在线") } else { Text("离线 · 保留索引") }
                }.font(.caption).foregroundStyle(online ? Color.secondary : LibraryPalette.offline)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

    private func backplate(inset: CGFloat, opacity: Double) -> some View {
        let plate = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return plate.fill(LibraryPalette.stack.opacity(opacity))
            .overlay { plate.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5) }
            .frame(height: 28).padding(.horizontal, inset)
    }
}
