import MediaEngine
import SwiftUI

struct DirectoryCard: View {
    let folder: Folder
    var online: Bool?
    let images: ImageStore
    let connection: ServerConnection
    @Environment(\.displayScale) private var scale
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                GeometryReader { geometry in
                    AssetImage(
                        asset: .cover(folder), fallbackID: folder.id, pixels: Int(geometry.size.width * scale),
                        images: images, connection: connection
                    )
                    .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                }
            }.clipShape(RoundedRectangle(cornerRadius: 14))
            Text(folder.name).font(.headline).lineLimit(2, reservesSpace: true)
            if let online {
                Label {
                    if online { Text("在线") } else { Text("离线") }
                } icon: {
                    Circle().fill(online ? .green : .orange).frame(width: 8, height: 8)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
}
