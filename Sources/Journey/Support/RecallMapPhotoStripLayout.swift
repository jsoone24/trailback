import SwiftUI

/// The sizes and the placing of the map's photo preview. It is exactly as wide as the photos it shows:
/// one, two or at most three cells in a row read from the first, scrolled sideways for more. A spot of
/// more than three can open downward into a grid three cells wide and up to three rows high. Plain
/// arithmetic, so the preview's size, its side of the marker and where it stands can be tested without
/// a view.
enum RecallMapPhotoStripLayout {
  static let thumbnail = CGSize(width: 160, height: 120)
  static let spacing: CGFloat = 8
  static let padding: CGFloat = 12
  /// How many photos stand side by side at most: the row's window and the grid's columns.
  static let visibleCount = 3
  /// How many rows the opened grid shows at once.
  static let maxRows = 3
  /// The line above the photos (the day and "사진 N장") and the time under a thumbnail.
  static let captionHeight: CGFloat = 20
  /// The room a popover takes between its marker and its edge.
  static let gap: CGFloat = 16

  /// A photo with its time under it.
  static var cell: CGSize { CGSize(width: thumbnail.width, height: thumbnail.height + captionHeight) }

  /// The cells side by side for a spot of `count` photos: one, two, or three for three and more.
  static func columns(count: Int) -> Int { min(max(count, 1), visibleCount) }

  /// Whether the row holds more photos than it shows, so it scrolls sideways and can open into the grid.
  static func expands(count: Int) -> Bool { count > visibleCount }

  /// All the rows of the opened grid, three photos to a row.
  static func rows(count: Int) -> Int { (max(count, 1) + visibleCount - 1) / visibleCount }

  /// The rows the opened grid shows at once: two for four to six photos, three for seven and more.
  static func visibleRows(count: Int) -> Int { min(rows(count: count), maxRows) }

  /// Whether the opened grid holds more rows than it shows, so it scrolls down.
  static func scrollsDown(count: Int) -> Bool { rows(count: count) > maxRows }

  /// The row's window: as wide as its photos up to three, so nothing is cut at either end and no room
  /// is kept for photos that are not there.
  static func stripWidth(count: Int) -> CGFloat {
    let shown = CGFloat(columns(count: count))
    return shown * thumbnail.width + (shown - 1) * spacing
  }

  /// All the row's photos side by side: wider than the window only for more than three.
  static func contentWidth(count: Int) -> CGFloat {
    let all = CGFloat(max(count, 1))
    return all * thumbnail.width + (all - 1) * spacing
  }

  /// The preview's width, the same for the row and for the opened grid.
  static func panelWidth(count: Int) -> CGFloat { panelSize(count: count).width }

  /// The room under the caption: one row of cells, or the grid's rows when a spot of more than three is
  /// opened. Opening never changes the width, so the preview grows straight away from its marker.
  static func bodySize(count: Int, expanded: Bool = false) -> CGSize {
    let shown = CGFloat(expanded && expands(count: count) ? visibleRows(count: count) : 1)
    return CGSize(width: stripWidth(count: count), height: shown * cell.height + (shown - 1) * spacing)
  }

  /// The preview's size for a spot of `count` photos, as a row or opened into its grid.
  static func panelSize(count: Int, expanded: Bool = false) -> CGSize {
    let body = bodySize(count: count, expanded: expanded)
    return CGSize(width: body.width + 2 * padding, height: captionHeight + spacing + body.height + 2 * padding)
  }

  /// The side of the marker the preview opens on for a spot of `count` photos. A popover stays attached
  /// to its marker, so it grows away from it: below the marker the grid opens downward, above it
  /// upward. Below when the opened grid stays inside the map there, else above when it does there;
  /// when neither holds it, the side that suits the row seen on every hover, below first.
  static func edge(anchor: CGPoint, map: CGSize, count: Int) -> Edge {
    let opened = panelSize(count: count, expanded: true)
    for side in [Edge.bottom, .top] where overflow(frame(anchor: anchor, panel: opened, edge: side), map: map) == 0 {
      return side
    }
    return edge(anchor: anchor, map: map, panel: panelSize(count: count))
  }

  /// Whether the caption and its button stand under the photos: for a preview above its marker, whose
  /// bottom edge is the one that stays, so the button is still under the pointer after it is pressed.
  static func captionBelow(edge: Edge) -> Bool { edge == .top }

  /// How long the preview stays after its button resized it, should that leave the pointer outside
  /// (a preview beside its marker grows and shrinks both ways), so the pointer can come back to it.
  static let resizeHold: Duration = .seconds(2)

  /// The first photo of the grid row that holds the photo at `index`, after stepping `stepRows` rows:
  /// kept within the grid, so the first row and the last are both reached and never passed.
  static func gridLeadingIndex(from index: Int, stepRows: Int = 0, count: Int) -> Int {
    let last = max(0, rows(count: count) - maxRows)
    return min(max(index / visibleCount + stepRows, 0), last) * visibleCount
  }

  /// The photo the row starts at when the grid closes with the photo at `index` in its top row.
  static func rowLeadingIndex(fromGrid index: Int, count: Int) -> Int {
    min(max(index, 0) / visibleCount * visibleCount, lastLeadingIndex(count: count))
  }

  /// The photos in view, counted from one, for the caption's "1–3 / N": the row's three from the
  /// photo at `leading`, or the grid's rows from the row that holds it.
  static func visibleRange(leading: Int, count: Int, expanded: Bool) -> ClosedRange<Int> {
    guard count > 0 else { return 0...0 }
    let first = expanded ? gridLeadingIndex(from: leading, count: count) : leadingIndex(from: leading, step: 0, count: count)
    let shown = expanded ? visibleRows(count: count) * visibleCount : visibleCount
    return (first + 1)...min(first + shown, count)
  }

  /// How far a wheel that reports points (a trackpad, a smooth wheel) turns for one photo.
  static let wheelPointsPerPhoto: CGFloat = 48

  /// The photos a wheel event moves the strip by when it turns up or down: forward for a turn down.
  /// A wheel that reports notches moves one photo a notch; one that reports points adds them in
  /// `carry` and moves a photo for every `wheelPointsPerPhoto`. `nil` for an event that turns
  /// sideways, which the scroll view takes itself.
  static func wheelSteps(deltaX: CGFloat, deltaY: CGFloat, precise: Bool, carry: inout CGFloat) -> Int? {
    guard deltaY != 0, deltaY.magnitude > deltaX.magnitude else { return nil }
    guard precise else { carry = 0; return deltaY < 0 ? 1 : -1 }
    if carry * -deltaY < 0 { carry = 0 }
    carry -= deltaY
    let steps = Int((carry / wheelPointsPerPhoto).rounded(.towardZero))
    carry -= CGFloat(steps) * wheelPointsPerPhoto
    return steps
  }

  /// The photo the strip starts at: always the first, whichever photo is selected.
  static func initialTarget<ID>(_ ids: [ID]) -> ID? { ids.first }

  /// The last photo that may stand at the strip's leading edge: with it there, the last photo is whole
  /// at the trailing edge.
  static func lastLeadingIndex(count: Int) -> Int { max(0, count - visibleCount) }

  /// The photo at the leading edge after stepping `step` photos from `index`, kept within the strip so
  /// the first and the last photo are both reached and never passed.
  static func leadingIndex(from index: Int, step: Int, count: Int) -> Int {
    min(max(index + step, 0), lastLeadingIndex(count: count))
  }

  /// Where the preview lies on the map when it opens on `edge` of a marker at `anchor`, centred on it.
  static func frame(anchor: CGPoint, panel: CGSize, edge: Edge) -> CGRect {
    switch edge {
    case .bottom: CGRect(x: anchor.x - panel.width / 2, y: anchor.y + gap, width: panel.width, height: panel.height)
    case .top: CGRect(x: anchor.x - panel.width / 2, y: anchor.y - gap - panel.height, width: panel.width, height: panel.height)
    case .trailing: CGRect(x: anchor.x + gap, y: anchor.y - panel.height / 2, width: panel.width, height: panel.height)
    case .leading: CGRect(x: anchor.x - gap - panel.width, y: anchor.y - panel.height / 2, width: panel.width, height: panel.height)
    }
  }

  /// How much of the preview would lie outside the map: zero when it is wholly inside.
  static func overflow(_ frame: CGRect, map: CGSize) -> CGFloat {
    max(0, -frame.minX) + max(0, frame.maxX - map.width) + max(0, -frame.minY) + max(0, frame.maxY - map.height)
  }

  /// The side of the marker the preview opens on: below it when that keeps the preview inside the map,
  /// else the first of above, right and left that does, else the side that leaves least outside.
  static func edge(anchor: CGPoint, map: CGSize, panel: CGSize) -> Edge {
    let order: [Edge] = [.bottom, .top, .trailing, .leading]
    var best = Edge.bottom, least = CGFloat.infinity
    for edge in order {
      let over = overflow(frame(anchor: anchor, panel: panel, edge: edge), map: map)
      if over == 0 { return edge }
      if over < least { best = edge; least = over }
    }
    return best
  }
}
