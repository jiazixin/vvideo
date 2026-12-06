import Foundation
import Testing

@testable import vvideo

@MainActor struct AlbumGeometryTests {
    func layout(_ ratios: [CGFloat]) -> AlbumGeometry {
        .make(ratios: ratios, width: 360, screen: CGSize(width: 430, height: 932), density: 3)
    }
    @Test func twoSquaresShareTopWithTwoPointGutter() {
        let geometry = layout([1, 1])
        let left = geometry.tiles[0]
        let right = geometry.tiles[1]
        #expect(left.frame.minY == right.frame.minY)
        #expect(abs(right.frame.minX - left.frame.maxX - 2) < 0.001)
        #expect(left.topLeft == 15 && left.topRight == 4)
        #expect(right.frame.maxX == 360)
    }
    @Test func portraitLeadSpansRows() {
        let tiles = layout([0.6, 1.3, 1.2]).tiles
        #expect(tiles[0].frame.maxY == tiles[2].frame.maxY)
        #expect(tiles[1].frame.minY == 0 && tiles[2].frame.minY > 0)
    }
    @Test(arguments: 1...10) func completeBoundedLayouts(count: Int) {
        let ratios: [CGFloat] = [0.55, 1.6, 1, 0.8, 1.7, 1.3, 0.7, 1.1, 1.9, 1.5]
        let geometry = layout(Array(ratios.prefix(count)))
        #expect(geometry.tiles.count == count)
        for tile in geometry.tiles {
            #expect(tile.frame.width > 0 && tile.frame.height > 0 && tile.frame.maxX <= 360.001)
            #expect(tile.frame.maxY <= geometry.height + 0.001)
        }
    }
    @Test func invalidRatiosRemainFinite() { #expect(layout([.nan, 0, -1]).height.isFinite) }
}
