// Adapted from MessageObject.GroupedMessages.calculate(), Telegram for Android,
// Copyright Nikolai Kudashov 2013–2018, GPL-2.0-or-later. See NOTICE.
import Foundation

nonisolated struct TilePosition {
    let row: Int
    let lastRow: Int
    var width: CGFloat
    let height: CGFloat
    let offset: CGFloat
    let left: Bool
    let right: Bool
}

nonisolated enum TelegramGroupedLayout {
    static func positions(_ ratios: [CGFloat], shortSide: CGFloat, density: CGFloat) -> [TilePosition] {
        guard (1...10).contains(ratios.count), shortSide > 0, density > 0 else { return [] }
        let r = ratios.map { $0.isFinite && $0 > 0 ? $0 : 1 }
        let w: CGFloat = 800
        let h: CGFloat = 814
        let scale = shortSide * density / w
        let minWidth = floor(ceil(120 * density) / scale)
        let pad = floor(ceil(40 * density) / scale)
        let minH = ceil(100 * density) / h
        let average = (1 + r.reduce(0, +)) / CGFloat(r.count)
        let pattern = r.map { $0 > 1.2 ? "w" : $0 < 0.8 ? "n" : "q" }.joined()
        func tile(
            _ row: Int, _ width: CGFloat, _ height: CGFloat, _ left: Bool, _ right: Bool, last: Int? = nil,
            offset: CGFloat = 0
        ) -> TilePosition {
            TilePosition(
                row: row, lastRow: last ?? row, width: width, height: height, offset: offset, left: left, right: right)
        }
        if r.count == 1 { return [tile(0, w, round(min(w / r[0], h / 2)) / h, true, true)] }
        if !r.contains(where: { $0 > 2 }) {
            switch r.count {
            case 2:
                if pattern == "ww", average > 1.4 * w / h, r[0] - r[1] < 0.2 {
                    let height = round(min(w / r[0], w / r[1], h / 2)) / h
                    return [tile(0, w, height, true, true), tile(1, w, height, true, true)]
                }
                let equal = pattern == "ww" || pattern == "qq"
                let a = equal ? w / 2 : max(minWidth, w - max(0.4 * w, round(w / r[0] / (1 / r[0] + 1 / r[1]))))
                let height = round(min(h, a / r[0], (w - a) / r[1])) / h
                return [tile(0, a, height, true, false), tile(0, w - a, height, false, true)]
            case 3 where pattern.hasPrefix("n"):
                let lower = min(h / 2, round(r[1] * w / (r[2] + r[1])))
                let upper = h - lower
                let small = floor(max(minWidth, min(w / 2, round(min(lower * r[2], upper * r[1])))))
                let large = round(min(h * r[0] + pad, w - small))
                return [
                    tile(0, large, 1, true, false, last: 1), tile(0, small, upper / h, false, true),
                    tile(1, small, lower / h, false, true, offset: large),
                ]
            case 3:
                let top = round(min(w / r[0], h * 0.66)) / h
                let bottom = max(minH, min(h - top, round(min(w / 2 / r[1], w / 2 / r[2]))) / h)
                return [
                    tile(0, w, top, true, true), tile(1, w / 2, bottom, true, false),
                    tile(1, w / 2, bottom, false, true),
                ]
            case 4 where pattern.hasPrefix("w"):
                let top = round(min(w / r[0], h * 0.66)) / h
                let lower = round(w / (r[1] + r[2] + r[3]))
                var a = floor(max(minWidth, min(w * 0.4, lower * r[1])))
                var c = floor(max(minWidth, w * 0.33, lower * r[3]))
                let diff = max(0, ceil(58 * density) - (w - a - c))
                a -= floor(diff / 2)
                c -= diff - floor(diff / 2)
                let height = max(minH, min(h - top, lower) / h)
                return [
                    tile(0, w, top, true, true), tile(1, a, height, true, false),
                    tile(1, w - a - c, height, false, false), tile(1, c, height, false, true),
                ]
            case 4:
                let small = max(minWidth, round(h / (1 / r[1] + 1 / r[2] + 1 / r[3])))
                let a = min(0.33, max(ceil(120 * density), small / r[1]) / h)
                let b = min(0.33, max(ceil(120 * density), small / r[2]) / h)
                let large = round(min(h * r[0] + pad, w - small))
                return [
                    tile(0, large, 1, true, false, last: 2), tile(0, small, a, false, true),
                    tile(1, small, b, false, true, offset: large),
                    tile(2, small, 1 - a - b, false, true, offset: large),
                ]
            default: break
            }
        }
        let cropped = r.map { max(0.66667, min(1.7, average > 1.1 ? max(1, $0) : min(1, $0))) }
        var bestScore = CGFloat.infinity
        var best: [TilePosition] = []
        func consider(_ counts: [Int]) {
            var index = 0
            var rows: [TilePosition] = []
            var heights: [CGFloat] = []
            for (row, count) in counts.enumerated() {
                let height = w / cropped[index..<index + count].reduce(0, +)
                heights.append(height)
                var remainder = w
                for column in 0..<count {
                    let width = column == count - 1 ? remainder : floor(cropped[index] * height)
                    rows.append(tile(row, width, max(minH, height / h), column == 0, column == count - 1))
                    remainder -= width
                    index += 1
                }
            }
            var score = abs(heights.reduce(0, +) - 1064)
            if zip(counts, counts.dropFirst()).contains(where: { $0.0 > $0.1 }) { score *= 1.2 }
            if (heights.min() ?? 0) < minWidth { score *= 1.5 }
            if score < bestScore {
                bestScore = score
                best = rows
            }
        }
        func divide(_ remaining: Int, _ lines: Int, _ counts: [Int], total: Int) {
            if lines == 0 {
                if remaining == 0 { consider(counts) }
                return
            }
            let limit = total == 3 && counts.count == 1 && average < 0.85 ? 4 : 3
            guard remaining >= lines else { return }
            for count in 1...min(limit, remaining - lines + 1) {
                divide(remaining - count, lines - 1, counts + [count], total: total)
            }
        }
        for lines in 2...4 { divide(r.count, lines, [], total: lines) }
        return best
    }
}
