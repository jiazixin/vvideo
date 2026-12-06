import Foundation

nonisolated struct PageWindow<Item: Decodable & Identifiable & Sendable>: Sendable {
    private(set) var pages: [CursorPage<Item>] = []
    private(set) var items: [Item] = []
    private(set) var atStart = false
    private var atEnd = false
    var next: String? { atEnd ? nil : pages.last?.next }
    var previous: String? { atStart ? nil : pages.first?.previous }
    mutating func reset(_ page: CursorPage<Item>, fromStart: Bool) {
        pages = [page]
        items = page.items
        atStart = fromStart || page.previous == nil
        atEnd = page.next == nil
    }
    mutating func add(_ page: CursorPage<Item>, before: Bool) {
        if page.items.isEmpty {
            if before { atStart = true } else { atEnd = true }
            return
        }
        if before {
            pages.insert(page, at: 0)
            atStart = page.previous == nil
            if pages.count > 3 {
                pages.removeLast()
                atEnd = false
            }
        } else {
            pages.append(page)
            atEnd = page.next == nil
            if pages.count > 3 {
                pages.removeFirst()
                atStart = false
            }
        }
        var seen = Set<Item.ID>()
        items = pages.flatMap(\.items).filter { seen.insert($0.id).inserted }
    }
}
