import Foundation

struct ListPosition: Equatable {
    let row: String
    let offset: CGFloat
    let width: CGFloat
}
final class FolderOffsets {
    private var positions: [Int64: ListPosition] = [:]
    private var order: [Int64] = []
    func get(_ folder: Folder) -> ListPosition? { positions[folder.id] }
    func set(_ position: ListPosition?, for folder: Folder) {
        if order.last == folder.id, position != nil {
            positions[folder.id] = position
            return
        }
        order.removeAll { $0 == folder.id }
        positions[folder.id] = position
        if position != nil { order.append(folder.id) }
        if order.count > 64 { positions.removeValue(forKey: order.removeFirst()) }
    }
}
