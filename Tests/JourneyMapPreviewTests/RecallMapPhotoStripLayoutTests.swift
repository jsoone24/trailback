import Testing
import Foundation
import SwiftUI
@testable import Journey

/// The map's photo preview: how wide it is for a spot of one, two, three and many photos, which photo
/// its strip starts at and how far it steps, and the side of the marker it opens on near each edge of
/// the map. Plain numbers only; no photos and no places.
struct RecallMapPhotoStripLayoutTests {
    private typealias Layout = RecallMapPhotoStripLayout
    private static let map = CGSize(width: 900, height: 600)

    private static let counts = [1, 2, 3, 4, 6, 7, 9, 10, 109]

    /// The row: one, two or three cells wide and one cell high, with no room kept for absent photos.
    @Test func theRowIsExactlyAsWideAsThePhotosItShows() {
        let padding = 2 * Layout.padding, photo = Layout.thumbnail.width, gap = Layout.spacing
        let columns = [1: 1, 2: 2, 3: 3, 4: 3, 6: 3, 7: 3, 9: 3, 10: 3, 109: 3]
        for count in Self.counts {
            let shown = CGFloat(columns[count]!)
            #expect(Layout.columns(count: count) == columns[count])
            let body = Layout.bodySize(count: count), size = Layout.panelSize(count: count)
            #expect(Layout.stripWidth(count: count) == body.width)
            #expect(body.width == shown * photo + (shown - 1) * gap)
            #expect(body.height == Layout.cell.height)
            #expect(size.width == body.width + padding)
            #expect(size.height == Layout.captionHeight + gap + body.height + padding)
            #expect(Layout.panelWidth(count: count) == size.width)
            // Only a spot of more than three scrolls sideways and carries the button.
            #expect(Layout.expands(count: count) == (count > 3))
            #expect((Layout.contentWidth(count: count) > body.width) == (count > 3))
        }
        #expect(Layout.contentWidth(count: 10) == 10 * photo + 9 * gap)
        #expect(Layout.panelWidth(count: 1) < Layout.panelWidth(count: 2))
        #expect(Layout.panelWidth(count: 2) < Layout.panelWidth(count: 3))
        #expect(Layout.cell == CGSize(width: photo, height: Layout.thumbnail.height + Layout.captionHeight))
    }

    /// The opened grid: the row's width, two rows for four to six photos, three for seven and more.
    @Test func theGridGrowsDownwardToThreeRowsAtMost() {
        let rows = [1: 1, 2: 1, 3: 1, 4: 2, 6: 2, 7: 3, 9: 3, 10: 4, 109: 37]
        let shownRows = [1: 1, 2: 1, 3: 1, 4: 2, 6: 2, 7: 3, 9: 3, 10: 3, 109: 3]
        for count in Self.counts {
            #expect(Layout.rows(count: count) == rows[count])
            #expect(Layout.visibleRows(count: count) == shownRows[count])
            #expect(Layout.scrollsDown(count: count) == (count > 9))
            let shown = CGFloat(shownRows[count]!)
            let row = Layout.panelSize(count: count), open = Layout.panelSize(count: count, expanded: true)
            let body = Layout.bodySize(count: count, expanded: true)
            #expect(open.width == row.width)
            #expect(body.height == shown * Layout.cell.height + (shown - 1) * Layout.spacing)
            #expect(open.height == row.height + (shown - 1) * (Layout.cell.height + Layout.spacing))
            #expect(open.height <= Layout.panelSize(count: 109, expanded: true).height)
            // A spot that cannot open is one size whatever is asked.
            if count <= 3 { #expect(open == row) }
        }
        #expect(Layout.panelSize(count: 10, expanded: true) == Layout.panelSize(count: 109, expanded: true))
        #expect(Layout.panelSize(count: 6, expanded: true).height < Layout.panelSize(count: 7, expanded: true).height)
    }

    @Test func theFirstPhotoIsReachedInTheRowAndInTheGrid() {
        for count in Self.counts {
            #expect(Layout.leadingIndex(from: count, step: -count, count: count) == 0)
            #expect(Layout.gridLeadingIndex(from: count - 1, stepRows: -count, count: count) == 0)
            #expect(Layout.rowLeadingIndex(fromGrid: 0, count: count) == 0)
            #expect(Layout.visibleRange(leading: 0, count: count, expanded: false) == 1...min(3, count))
            #expect(Layout.visibleRange(leading: 0, count: count, expanded: true)
                == 1...min(Layout.visibleRows(count: count) * 3, count))
            // The last photo is reached too: stepping on stops with it in view.
            let end = Layout.gridLeadingIndex(from: 0, stepRows: count, count: count)
            #expect(end % 3 == 0)
            #expect(Layout.visibleRange(leading: end, count: count, expanded: true).upperBound == count)
            #expect(Layout.visibleRange(leading: count - 1, count: count, expanded: false).upperBound == count)
        }
    }

    @Test func openingAndClosingKeepThePhotoThatStoodFirstInView() {
        // The row stood at the eighth of 109: the grid opens on the row that holds it.
        #expect(Layout.gridLeadingIndex(from: 7, count: 109) == 6)
        #expect(Layout.visibleRange(leading: 7, count: 109, expanded: true) == 7...15)
        // Near the end the grid stops with its last row at the bottom.
        #expect(Layout.gridLeadingIndex(from: 108, count: 109) == 102)
        #expect(Layout.gridLeadingIndex(from: 5, count: 6) == 0)
        #expect(Layout.gridLeadingIndex(from: 6, stepRows: 1, count: 109) == 9)
        #expect(Layout.gridLeadingIndex(from: 6, stepRows: -1, count: 109) == 3)
        // Closing starts the row at the grid's top row, or as far on as leaves the last photo whole.
        #expect(Layout.rowLeadingIndex(fromGrid: 7, count: 109) == 6)
        #expect(Layout.rowLeadingIndex(fromGrid: 102, count: 109) == 102)
        #expect(Layout.rowLeadingIndex(fromGrid: 3, count: 4) == 1)
        #expect(Layout.visibleRange(leading: 6, count: 109, expanded: false) == 7...9)
        #expect(Layout.visibleRange(leading: 0, count: 0, expanded: false) == 0...0)
    }

    @Test func aWheelTurnedUpOrDownMovesThePhotosSideways() {
        var carry: CGFloat = 0
        // A plain wheel: one photo a notch, forward for a turn down, whatever the notch's size.
        #expect(Layout.wheelSteps(deltaX: 0, deltaY: -1, precise: false, carry: &carry) == 1)
        #expect(Layout.wheelSteps(deltaX: 0, deltaY: 3, precise: false, carry: &carry) == -1)
        // A turn sideways, or none, is left to the scroll view.
        #expect(Layout.wheelSteps(deltaX: -5, deltaY: -2, precise: true, carry: &carry) == nil)
        #expect(Layout.wheelSteps(deltaX: 4, deltaY: 1, precise: false, carry: &carry) == nil)
        #expect(Layout.wheelSteps(deltaX: 0, deltaY: 0, precise: true, carry: &carry) == nil)
        // A wheel that reports points is taken too, and moves a photo for every stretch of points.
        carry = 0
        let per = Layout.wheelPointsPerPhoto
        #expect(Layout.wheelSteps(deltaX: 0, deltaY: -per / 2, precise: true, carry: &carry) == 0)
        #expect(Layout.wheelSteps(deltaX: 0, deltaY: -per / 2, precise: true, carry: &carry) == 1)
        #expect(carry == 0)
        #expect(Layout.wheelSteps(deltaX: 0, deltaY: -2.5 * per, precise: true, carry: &carry) == 2)
        // Turning back drops what was left over, and goes the other way.
        #expect(Layout.wheelSteps(deltaX: 0, deltaY: per, precise: true, carry: &carry) == -1)
        var total = 0
        carry = 0
        for _ in 0..<96 { total += Layout.wheelSteps(deltaX: 0, deltaY: -1, precise: true, carry: &carry) ?? 0 }
        #expect(total == Int(96 / per))
    }

    @Test func theStripStartsAtTheFirstPhotoAndReachesBothEnds() {
        let ids = (0..<10).map { _ in UUID() }
        #expect(Layout.initialTarget(ids) == ids[0])
        #expect(Layout.initialTarget([UUID]()) == nil)
        #expect(Layout.lastLeadingIndex(count: 10) == 7)
        #expect(Layout.lastLeadingIndex(count: 3) == 0)
        #expect(Layout.lastLeadingIndex(count: 1) == 0)
        // Stepping back from the start stays at the first photo; stepping on stops with the last whole.
        #expect(Layout.leadingIndex(from: 0, step: -1, count: 10) == 0)
        #expect(Layout.leadingIndex(from: 0, step: 1, count: 10) == 1)
        #expect(Layout.leadingIndex(from: 7, step: 1, count: 10) == 7)
        #expect(Layout.leadingIndex(from: 5, step: 40, count: 10) == 7)
        #expect(Layout.leadingIndex(from: 7, step: -40, count: 10) == 0)
        var index = 0
        for _ in 0..<20 { index = Layout.leadingIndex(from: index, step: 1, count: 10) }
        #expect(index + Layout.visibleCount == 10)
        for _ in 0..<20 { index = Layout.leadingIndex(from: index, step: -1, count: 10) }
        #expect(index == 0)
    }

    @Test func thePreviewOpensOnTheSideThatKeepsItInsideTheMap() {
        let panel = Layout.panelSize(count: 10), map = Self.map
        func placed(_ anchor: CGPoint) -> (edge: Edge, frame: CGRect) {
            let edge = Layout.edge(anchor: anchor, map: map, panel: panel)
            return (edge, Layout.frame(anchor: anchor, panel: panel, edge: edge))
        }
        let whole = CGRect(origin: .zero, size: map)
        // In the middle it opens below the marker, as before.
        #expect(placed(CGPoint(x: 450, y: 200)).edge == .bottom)
        // Near the bottom it opens above, near the left to the right, near the right to the left.
        #expect(placed(CGPoint(x: 450, y: 580)).edge == .top)
        #expect(placed(CGPoint(x: 20, y: 300)).edge == .trailing)
        #expect(placed(CGPoint(x: 880, y: 300)).edge == .leading)
        #expect(placed(CGPoint(x: 450, y: 10)).edge == .bottom)
        for anchor in [CGPoint(x: 450, y: 200), CGPoint(x: 450, y: 580), CGPoint(x: 20, y: 300), CGPoint(x: 880, y: 300), CGPoint(x: 450, y: 10)] {
            let frame = placed(anchor).frame
            #expect(whole.contains(frame))
            #expect(Layout.overflow(frame, map: map) == 0)
            #expect(!frame.contains(anchor))
        }
    }

    /// A popover grows away from its marker. Below it the grid opens downward under the caption; above
    /// it upward over a caption that stays at the bottom, so the button never leaves the pointer.
    @Test func theSideIsChosenSoTheGridOpensAwayFromTheMarkerInsideTheMap() {
        let map = Self.map
        func inside(_ anchor: CGPoint, _ count: Int, _ edge: Edge, expanded: Bool) -> Bool {
            let panel = Layout.panelSize(count: count, expanded: expanded)
            return Layout.overflow(Layout.frame(anchor: anchor, panel: panel, edge: edge), map: map) == 0
        }
        for count in Self.counts {
            // Near the top the opened grid fits below: it opens downward and stays inside the map.
            let high = CGPoint(x: 450, y: 40)
            #expect(Layout.edge(anchor: high, map: map, count: count) == .bottom)
            #expect(inside(high, count, .bottom, expanded: true))
            // Near the bottom it stands above, where the grid has room to open upward.
            let low = CGPoint(x: 450, y: 560)
            #expect(Layout.edge(anchor: low, map: map, count: count) == .top)
            #expect(inside(low, count, .top, expanded: true))
            // A spot that cannot open is placed exactly as its row is.
            if !Layout.expands(count: count) {
                for anchor in [high, low, CGPoint(x: 20, y: 300), CGPoint(x: 880, y: 300)] {
                    #expect(Layout.edge(anchor: anchor, map: map, count: count)
                        == Layout.edge(anchor: anchor, map: map, panel: Layout.panelSize(count: count)))
                }
            }
        }
        // Where the opened grid fits on neither side, the row decides: below while the row fits there,
        // never beside or above the marker for the sake of a grid that is not open.
        for count in [7, 10, 109] {
            for y in [200.0, 300.0, 390.0] {
                let anchor = CGPoint(x: 450, y: y)
                #expect(!inside(anchor, count, .bottom, expanded: true))
                #expect(!inside(anchor, count, .top, expanded: true))
                #expect(Layout.edge(anchor: anchor, map: map, count: count) == .bottom)
                #expect(inside(anchor, count, .bottom, expanded: false))
            }
        }
        // Four to six photos open two rows, which fit below from farther down the map.
        #expect(Layout.edge(anchor: CGPoint(x: 450, y: 240), map: map, count: 6) == .bottom)
        #expect(inside(CGPoint(x: 450, y: 240), 6, .bottom, expanded: true))
        #expect(Layout.edge(anchor: CGPoint(x: 450, y: 400), map: map, count: 6) == .top)
        // Too near a side for the row's width: beside the marker, as the row always was.
        #expect(Layout.edge(anchor: CGPoint(x: 20, y: 300), map: map, count: 10) == .trailing)
        #expect(Layout.edge(anchor: CGPoint(x: 880, y: 300), map: map, count: 10) == .leading)
        // The caption follows the edge that stays: under the photos only above the marker.
        #expect(Layout.captionBelow(edge: .top))
        for edge in [Edge.bottom, .leading, .trailing] { #expect(!Layout.captionBelow(edge: edge)) }
        #expect(Layout.resizeHold > .zero)
    }

    @Test func inACornerOrOnASmallMapItTakesTheSideThatLeavesLeastOutside() {
        let panel = Layout.panelSize(count: 10)
        for (anchor, map) in [(CGPoint(x: 5, y: 5), Self.map), (CGPoint(x: 895, y: 595), Self.map), (CGPoint(x: 100, y: 80), CGSize(width: 300, height: 200))] {
            let chosen = Layout.edge(anchor: anchor, map: map, panel: panel)
            let least = [Edge.bottom, .top, .trailing, .leading]
                .map { Layout.overflow(Layout.frame(anchor: anchor, panel: panel, edge: $0), map: map) }.min()
            #expect(Layout.overflow(Layout.frame(anchor: anchor, panel: panel, edge: chosen), map: map) == least)
        }
    }
}
