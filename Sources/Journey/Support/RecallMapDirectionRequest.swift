import Foundation
import JourneyCore
import MapKit
import SwiftUI

/// The direction marks a trip map lays out for one camera: arrows at an even on-screen spacing along
/// every drawn run, alternating with the run's mode icon where its mode is known.
struct RecallMapDirectionRequest: Equatable, Sendable {
  /// One drawn line offered to the marks, before lines that continue one another are joined.
  struct Piece: Sendable {
    let id: String
    let dayKey: String?
    let start: Date
    let geometry: [GeoCoordinate]
    /// How the line was travelled, when known.
    var mode: TravelMode? = nil
    /// A connection without evidence ("미확인"): its marks are faint arrows only.
    var faint = false
    /// The transport-mode run the line belongs to (`RecallMapBuilder.modeRuns`), if any.
    var run: String? = nil
    /// False for a line whose marks are its own (location samples): it is never joined to another.
    var joins = true
    /// A 기타 move's line (`RecallOtherMode`): its `.unknown` mode is kept and marked.
    var ownerNamed = false
  }
  /// A whole run the marks are spaced along: its parts one after another, each with its own mode.
  struct Path: Equatable, Sendable {
    let id: String
    let dayKey: String?
    let parts: [RecallRouteDirection.Part]
    init(id: String, dayKey: String?, parts: [RecallRouteDirection.Part]) {
      self.id = id; self.dayKey = dayKey; self.parts = parts
    }
    init(id: String, dayKey: String?, geometry: [GeoCoordinate], mode: TravelMode? = nil, faint: Bool = false) {
      self.init(id: id, dayKey: dayKey, parts: [.init(geometry: geometry, mode: mode, faint: faint)])
    }
  }
  struct Arrow: Identifiable, Equatable, Sendable {
    var id: String { direction.id }
    let direction: RecallRouteDirection
    let dayKey: String?
    let look: RecallRouteDirection.Look
  }
  /// An arrow with the points MapKit draws its arrowhead by: one filled shape, no rim to stroke, so
  /// each arrow is a single overlay that is cheap to draw. The map gets the shape as points, not as an `MKPolygon`,
  /// so an arrow that stays where it is keeps its overlay across redraws (see
  /// `RecallMapPresentation.mapLine(key:geometry:generation:tolerance:)`).
  struct ShownArrow: Identifiable {
    var id: String { arrow.id }
    let arrow: Arrow
    let head: [CLLocationCoordinate2D]
    init(_ arrow: Arrow) {
      self.arrow = arrow
      head = arrow.direction.chevron.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }
  }
  /// The runs in time order; the shown day's are marked first.
  let paths: [Path]
  let selectedDay: String
  /// The whole-trip map: wider spacing and a small cap, since MapKit pays for every overlay on each change.
  let overview: Bool
  /// The camera the arrows are laid out for, in steps: a small pan or zoom leaves the request equal.
  let projection: RecallMapProjection
  /// How far, in points, marks keep from a photo on the map: an icon, or a small dot.
  let photoClearance: Double
  init(paths: [Path], projection: RecallMapProjection, enabled: Bool, selectedDay: String, overview: Bool = false,
    photoClearance: Double = 0)
  {
    self.paths = enabled ? paths : []
    self.selectedDay = selectedDay
    self.overview = overview
    self.projection = projection
    self.photoClearance = photoClearance
  }

  /// Marks on screen at most, and beside it, where they wait for a pan. Past the on-screen cap the
  /// spacing widens for every line at once before any mark is dropped: once on the day map, up to
  /// three times on the whole-trip map.
  static let screenCap = 160
  static let besideCap = 80
  static let overviewCap = 32
  /// Mode icons are SwiftUI annotations, dearer than arrows: past this many on screen only one mark
  /// in three is an icon, and no more than this many are icons in all, on screen first.
  static let iconCap = 60
  /// The whole-trip map's icons: one per run, the longest runs on screen first.
  static let overviewIconCap = 12
  /// A mark closer than this to one already placed, in points, is left out.
  static let clearancePoints = 23.0
  /// How far marks keep from a photo icon and from a photo dot, in points.
  static let photoIconClearance = 18.0
  static let photoDotClearance = 8.0

  /// Joins lines that continue one another into whole runs: the lines of one transport-mode run,
  /// and lines on the same day where one starts at the point the last one stopped. Each line stays a
  /// part with its own mode and faintness, so the spacing runs on across them while the marks still
  /// say what each part is. Lines that start together keep the order they were given in.
  static func joined(_ pieces: [Piece]) -> [Path] {
    var paths: [(id: String, dayKey: String?, parts: [RecallRouteDirection.Part], joins: Bool)] = []
    var byRun: [String: Int] = [:]
    var last: Int?
    let ordered = pieces.enumerated().sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
    for piece in ordered where piece.geometry.count >= 2 {
      let part = RecallRouteDirection.Part(geometry: piece.geometry, mode: piece.mode, faint: piece.faint, ownerNamed: piece.ownerNamed)
      let target: Int?
      if !piece.joins {
        target = nil
      } else if let run = piece.run, let index = byRun[run], paths[index].joins, paths[index].dayKey == piece.dayKey {
        target = index
      } else if let index = last, paths[index].joins, paths[index].dayKey == piece.dayKey,
        let end = paths[index].parts.last?.geometry.last,
        let first = piece.geometry.first, GeoMath.distance(end, first) < 1
      {
        target = index
      } else {
        target = nil
      }
      let index: Int
      if let target {
        paths[target].parts.append(part)
        index = target
      } else {
        paths.append((piece.id, piece.dayKey, [part], piece.joins))
        index = paths.count - 1
      }
      if piece.joins, let run = piece.run { byRun[run] = index }
      last = index
    }
    return paths.map { Path(id: $0.id, dayKey: $0.dayKey, parts: $0.parts) }
  }

  /// Where each run's marks start within the spacing, from its place in time order. Runs one or two
  /// apart differ by at least a quarter of the spacing, more than the clearance, so runs over the
  /// same road keep each other's marks.
  static func phase(_ ordinal: Int) -> Double {
    let turn = (0.5 + 0.37 * Double(ordinal)).truncatingRemainder(dividingBy: 1)
    return turn.isFinite && (0..<1).contains(turn) ? turn : 0.5
  }

  /// One mark kept, with what it is drawn as on the whole-trip map (its run's icon).
  private struct Kept {
    let mark: RecallRouteDirection.Mark
    let dayKey: String?
    let onScreen: Bool
    var icon: TravelMode? = nil
  }

  /// The marks of every run, the shown day's first. Each run's marks keep their ids and places within
  /// a zoom step, so panning keeps them; a mark too close to one already placed, or to a photo in
  /// `photos`, is left out, and one that would sit on a pass the other way is moved half a spacing
  /// along. A run shorter than the spacing still gets one mark at its middle.
  func arrows(avoiding photos: [GeoCoordinate] = []) throws -> [Arrow] {
    guard !paths.isEmpty else { return [] }
    let center = try GeoCoordinate(latitude: projection.latitude, longitude: projection.longitude)
    let width = max(64, projection.width), height = max(64, projection.height)
    let metersPerPoint = max(0.02, projection.latitudeSpan * .pi / 180 * 6_371_008.8 / height)
    let screen = projection.screen
    let ordered = paths.enumerated().sorted {
      ($0.element.dayKey == selectedDay ? 0 : 1, $0.offset) < ($1.element.dayKey == selectedDay ? 0 : 1, $1.offset)
    }
    // Screen points near the region's center, for the clearance between marks.
    let cosine = max(0.01, cos(projection.latitude * .pi / 180))
    func point(_ coordinate: GeoCoordinate) -> (x: Double, y: Double) {
      var dx = coordinate.longitude - projection.longitude
      while dx > 180 { dx -= 360 }
      while dx < -180 { dx += 360 }
      return (dx * 111_320 * cosine / metersPerPoint, coordinate.latitude * 111_320 / metersPerPoint)
    }
    let clearance = Self.clearancePoints
    func cell(_ x: Double, _ y: Double) -> Int64 { Int64(floor(x / clearance)) &* 1_000_003 &+ Int64(floor(y / clearance)) }
    // The photos the marks keep clear of; a radius no wider than the clearance, so the cells next door hold them all.
    let photoRadius = min(clearance, max(0, photoClearance))
    var photoGrid: [Int64: [(x: Double, y: Double)]] = [:]
    if photoRadius > 0 {
      for photo in photos {
        let p = point(photo)
        photoGrid[cell(p.x, p.y), default: []].append(p)
      }
    }
    func nearPhoto(_ p: (x: Double, y: Double)) -> Bool {
      guard !photoGrid.isEmpty else { return false }
      let cx = Int64(floor(p.x / clearance)), cy = Int64(floor(p.y / clearance))
      for i in -1...1 {
        for j in -1...1 {
          if (photoGrid[(cx + Int64(i)) &* 1_000_003 &+ (cy + Int64(j))] ?? []).contains(where: { hypot($0.x - p.x, $0.y - p.y) < photoRadius }) {
            return true
          }
        }
      }
      return false
    }
    let cap = overview ? Self.overviewCap : Self.screenCap
    let besideCap = overview ? Self.overviewCap : Self.besideCap
    let iconCap = overview ? Self.overviewIconCap : Self.iconCap
    func region(_ path: Path, spacing: Double, ordinal: Int, halfStep: Bool = false) throws -> [RecallRouteDirection.Mark] {
      try RecallRouteDirection.marks(
        id: path.id, parts: path.parts, center: center,
        latitudeSpan: projection.latitudeSpan, longitudeSpan: projection.longitudeSpan,
        width: width, height: height, spacingPoints: spacing, phase: Self.phase(ordinal), halfStep: halfStep)
    }
    // The whole-trip map's run icons, the same at every spacing: the longest runs on screen first.
    var middles: [(mark: RecallRouteDirection.Mark, dayKey: String?, onScreen: Bool, points: Double, order: Int)] = []
    if overview {
      // Each run's middles stand alone: all runs at once, taken in time order as before.
      let found = try ParallelWork.orderedMap(ordered) { entry in
        try Task.checkCancellation()
        return try RecallRouteDirection.middles(
          id: entry.element.id, parts: entry.element.parts, center: center,
          latitudeSpan: projection.latitudeSpan, longitudeSpan: projection.longitudeSpan, width: width, height: height)
      }
      for ((_, path), runMiddles) in zip(ordered, found) {
        for (mark, points) in runMiddles {
          middles.append((mark, path.dayKey, screen.contains(mark.direction.coordinate), points, middles.count))
        }
      }
      middles.sort { ($0.onScreen ? 0 : 1, -$0.points, $0.order) < ($1.onScreen ? 0 : 1, -$1.points, $1.order) }
    }
    /// Places every run's marks at `spacing`; `crowded` when the screen had room for more than the cap.
    func place(spacing: Double) throws -> (kept: [Kept], crowded: Bool) {
      var grid: [Int64: [(x: Double, y: Double, heading: Double)]] = [:]
      var kept: [Kept] = []
      var onScreen = 0, beside = 0, crowded = false
      enum Outcome { case placed, blocked, opposite }
      func admit(_ mark: RecallRouteDirection.Mark, dayKey: String?, icon: TravelMode? = nil) -> Outcome {
        let p = point(mark.direction.coordinate)
        if nearPhoto(p) { return .blocked }
        let cx = Int64(floor(p.x / clearance)), cy = Int64(floor(p.y / clearance))
        var outcome = Outcome.placed
        search: for i in -1...1 {
          for j in -1...1 {
            for other in grid[(cx + Int64(i)) &* 1_000_003 &+ (cy + Int64(j))] ?? []
            where hypot(other.x - p.x, other.y - p.y) < clearance {
              // On a pass the other way along the same road, the mark may fit half a spacing on.
              outcome = icon == nil && abs(remainder(other.heading - mark.direction.heading, 360)) > 90 ? .opposite : .blocked
              break search
            }
          }
        }
        guard outcome == .placed else { return outcome }
        let shown = screen.contains(mark.direction.coordinate)
        if shown {
          guard onScreen < cap else { crowded = true; return .blocked }
          onScreen += 1
        } else {
          guard beside < besideCap else { return .blocked }
          beside += 1
        }
        // An icon has no way to point: any pass may come close to it.
        grid[cell(p.x, p.y), default: []].append((p.x, p.y, icon == nil ? mark.direction.heading : .nan))
        kept.append(Kept(mark: mark, dayKey: dayKey, onScreen: shown, icon: icon))
        return .placed
      }
      var icons = 0
      for middle in middles where icons < iconCap {
        guard let mode = middle.mark.mode else { continue }
        if admit(middle.mark, dayKey: middle.dayKey, icon: mode) == .placed { icons += 1 }
      }
      // Each run's marks at this spacing stand alone: all runs at once, each kept with its outcome and
      // admitted below in time order, so a run that fails fails where it did one run after another.
      let laidOut = try ParallelWork.orderedMap(ordered) { entry in
        Result { try region(entry.element, spacing: spacing, ordinal: entry.offset) }
      }
      // Each run's phase follows its place in time order, whichever day is shown.
      for ((ordinal, path), marks) in zip(ordered, laidOut) {
        try Task.checkCancellation()
        var later: [Int: RecallRouteDirection.Mark]?
        for mark in try marks.get() {
          guard admit(mark, dayKey: path.dayKey) == .opposite else { continue }
          if later == nil {
            later = Dictionary(try region(path, spacing: spacing, ordinal: ordinal, halfStep: true).map { ($0.index, $0) },
              uniquingKeysWith: { first, _ in first })
          }
          if let moved = later?[mark.index] { _ = admit(moved, dayKey: path.dayKey) }
        }
      }
      return (kept, crowded)
    }
    var spacing = overview ? RecallRouteDirection.overviewSpacingPoints : RecallRouteDirection.spacingPoints
    var kept: [Kept] = []
    let widenings = overview ? 3 : 1
    for attempt in 0...widenings {
      let made = try place(spacing: spacing)
      kept = made.kept
      // Too many for the screen: wider spacing on every line at once, before any is dropped.
      guard attempt < widenings, made.crowded else { break }
      spacing *= 2
    }
    if overview {
      return kept.map { Arrow(direction: $0.mark.direction, dayKey: $0.dayKey, look: $0.icon.map { .icon($0) } ?? $0.mark.look(iconEvery: 0)) }
    }
    // Icons alternate with arrows; with too many on screen, one mark in three, and no more than the
    // cap in all, those on screen first.
    let every = kept.lazy.filter { $0.onScreen && $0.mark.look(iconEvery: 2).isIcon }.count > iconCap ? 3 : 2
    var looks = kept.map { $0.mark.look(iconEvery: every) }
    var icons = 0
    for index in kept.indices.filter({ kept[$0].onScreen }) + kept.indices.filter({ !kept[$0].onScreen }) where looks[index].isIcon {
      if icons >= iconCap { looks[index] = .chevron } else { icons += 1 }
    }
    return kept.indices.map { Arrow(direction: kept[$0].mark.direction, dayKey: kept[$0].dayKey, look: looks[$0]) }
  }
}

/// The direction arrowheads of a trip map, each one filled polygon: the day's colour, or as faint as an
/// unconfirmed connection's line for an arrow along one. Compared as a whole, like the lines
/// (`RecallMapLineContent`), so a redraw of the map that leaves the arrows where they are hands
/// MapKit nothing.
struct RecallMapArrowheadContent: MapContent, Equatable {
  struct Head: Identifiable {
    let id: String
    let points: [CLLocationCoordinate2D]
    let dayNumber: Int?
    let faint: Bool
  }
  let heads: [Head]
  let satellite: Bool

  /// The arrowheads of `arrows`; mode icons are drawn as annotations, not here.
  init(_ arrows: [RecallMapDirectionRequest.ShownArrow], satellite: Bool, dayNumber: (String?) -> Int?) {
    self.satellite = satellite
    heads = arrows.compactMap { shown in
      switch shown.arrow.look {
      case .icon: nil
      case .faint: Head(id: shown.id, points: shown.head, dayNumber: nil, faint: true)
      case .chevron: Head(id: shown.id, points: shown.head, dayNumber: dayNumber(shown.arrow.dayKey), faint: false)
      }
    }
  }

  var body: some MapContent {
    ForEach(heads) { head in
      MapPolygon(coordinates: head.points)
        .foregroundStyle(head.faint ? RecallMapStyle.unknownLine(satellite: satellite) : RecallMapStyle.color(day: head.dayNumber, satellite: satellite))
    }
  }

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.satellite == rhs.satellite && lhs.heads.count == rhs.heads.count && zip(lhs.heads, rhs.heads).allSatisfy { a, b in
      a.id == b.id && a.dayNumber == b.dayNumber && a.faint == b.faint && RecallMapLineContent.same(a.points, b.points)
    }
  }
}
