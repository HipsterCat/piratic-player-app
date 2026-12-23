import CoreGraphics
import Testing
@testable import PiraticUI

struct ColumnFlowTests {
  private func frames(_ placements: [ColumnFlow.Placement], _ heights: [CGFloat], width: CGFloat,
                      maximum: Int = 3) -> (frames: [CGRect], height: CGFloat) {
    ColumnFlow.frames(placements, width: width, spacing: 10, maximum: maximum) { index, _ in heights[index] }
  }

  @Test func columnsFollowTheWidth() {
    func count(_ width: CGFloat, _ maximum: Int = 3) -> Int {
      ColumnFlow.columnCount(width: width, spacing: 10, maximum: maximum)
    }
    #expect(count(370) == 1)
    #expect(count(689) == 1)
    #expect(count(704) == 2)
    #expect(count(1336) == 2)
    #expect(count(1700) == 3)
    #expect(count(1700, 1) == 1)
    #expect(count(.infinity) == 1)
  }

  @Test func oneColumnKeepsTheOrder() {
    let result = frames([.init(place: .trailing, rank: 9), .init(), .init(place: .span)], [100, 50, 20], width: 370)
    #expect(result.frames.map(\.minY) == [0, 110, 170])
    #expect(result.frames.allSatisfy { $0.minX == 0 && $0.width == 370 })
    #expect(result.height == 190)
  }

  @Test func sidesStandBesideEachOtherAndSpanGoesUnder() {
    // Viewers' card, their reviews under everything, critics' card, a source card.
    let result = frames([.init(place: .leading), .init(place: .span, rank: 5), .init(place: .trailing),
                         .init(place: .any, rank: 3)],
                        [200, 80, 100, 60], width: 810)
    #expect(result.frames[0] == CGRect(x: 0, y: 0, width: 400, height: 200))
    #expect(result.frames[2] == CGRect(x: 410, y: 0, width: 400, height: 100))
    #expect(result.frames[3] == CGRect(x: 410, y: 110, width: 400, height: 60))
    #expect(result.frames[1] == CGRect(x: 0, y: 210, width: 810, height: 80))
    #expect(result.height == 290)
  }

  @Test func emptyItemsTakeNoGap() {
    let result = frames([.init(), .init(), .init()], [100, 0, 50], width: 370)
    #expect(result.frames[2].minY == 110)
    #expect(result.height == 160)
  }
}
