// Cell placement derived from Telegram's ChatMessageCell, GPL-2.0-or-later. See NOTICE.
import CoreGraphics
import Foundation

nonisolated struct AlbumGeometry: Equatable, Sendable {
    struct Tile: Equatable, Sendable {
        let frame: CGRect
        let topLeft: CGFloat
        let topRight: CGFloat
        let bottomLeft: CGFloat
        let bottomRight: CGFloat
    }
    let tiles: [Tile]
    let height: CGFloat
    static func make(ratios: [CGFloat], width: CGFloat, screen: CGSize, density: CGFloat) -> Self {
        let short = min(screen.width, screen.height)
        let long = max(screen.width, screen.height)
        let positions = TelegramGroupedLayout.positions(ratios, shortSide: short, density: density)
        guard let last = positions.map(\.lastRow).max(), width > 0 else { return Self(tiles: [], height: 0) }
        func units(_ value: CGFloat) -> CGFloat { ceil(value / 1000 * short * density) / density }
        var heights = Array(repeating: CGFloat.zero, count: last + 1)
        var rowWidths = heights
        for p in positions {
            rowWidths[p.row] += units(p.width) + units(p.offset)
            if p.row == p.lastRow {
                heights[p.row] = max(heights[p.row], ceil(long * density * 0.5 * p.height) / density)
            }
        }
        let tops = heights.reduce(into: [CGFloat.zero]) { sum, height in sum.append((sum.last ?? 0) + height) }
        var occupied = Array(repeating: CGFloat.zero, count: last + 1)
        let frames = positions.map { p in
            let w = units(p.width) + (p.right && p.row > 0 ? rowWidths[0] - rowWidths[p.row] : 0)
            let x = occupied[p.row] + units(p.offset)
            occupied[p.row] += w
            return CGRect(x: x, y: tops[p.row], width: w, height: tops[p.lastRow + 1] - tops[p.row])
        }
        let scale = width / max(1, frames.map(\.maxX).max() ?? 1)
        let height = (tops.last ?? 0) * scale
        let tiles = zip(positions, frames).map { p, frame in
            let x = frame.minX * scale
            let y = frame.minY * scale
            let bottom = p.lastRow == last
            let top = p.row == 0
            return Tile(
                frame: CGRect(
                    x: x, y: y, width: max(0, (p.right ? width : frame.maxX * scale - 2) - x),
                    height: max(0, (bottom ? height : frame.maxY * scale - 2) - y)), topLeft: top && p.left ? 15 : 4,
                topRight: top && p.right ? 15 : 4, bottomLeft: bottom && p.left ? 15 : 4,
                bottomRight: bottom && p.right ? 15 : 4)
        }
        return Self(tiles: tiles, height: height)
    }
}

actor AlbumLayoutCache {
    struct Key: Hashable {
        let ratios: [CGFloat]
        let width: CGFloat
        let screen: CGSize
        let density: CGFloat
    }
    private var entries: [Key: AlbumGeometry] = [:]
    private var order: [Key] = []
    func layout(_ key: Key) -> AlbumGeometry {
        if let hit = entries[key] {
            order.removeAll { $0 == key }
            order.append(key)
            return hit
        }
        let value = AlbumGeometry.make(ratios: key.ratios, width: key.width, screen: key.screen, density: key.density)
        entries[key] = value
        order.append(key)
        if order.count > 256 { entries.removeValue(forKey: order.removeFirst()) }
        return value
    }
}
