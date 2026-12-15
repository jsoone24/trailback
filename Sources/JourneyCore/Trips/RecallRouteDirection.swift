import Foundation

/// Map decoration over supplied route geometry. Never joins separate route parts.
public struct RecallRouteDirection: Identifiable, Equatable, Sendable {
  public let id: String
  public let coordinate: GeoCoordinate
  public let heading: Double
  /// The arrowhead's outline: one wing's end, the point, the other wing's end, the notch between them.
  /// The point lies on the line; on a line at least `arrowheadMinimumPoints` long the rest lies
  /// behind it, never beyond either end of the line.
  public let chevron: [GeoCoordinate]

  /// Each wing's length on screen, in points. A fixed size, so an arrow on a short edge reads as
  /// clearly as one on a long edge.
  public static let wingPoints = 18.0
  /// The angle between the line ahead and each wing: 180° less half the point's angle (60°).
  public static let wingAngle = 150.0
  /// How far behind the point the notch sits, as a share of the wings' reach back along the line.
  /// Shallow enough that the day's color still fills most of the arrow inside its rim.
  static let notchShare = 0.75
  /// How far the wings reach back along the line, in points.
  public static var reachPoints: Double { wingPoints * cos((180 - wingAngle) * .pi / 180) }
  /// The shortest line, in points, that gets an arrowhead: several arrows long, so the line's own
  /// look still shows around it and the point stays well inside the line.
  public static var arrowheadMinimumPoints: Double { 3 * reachPoints }
  /// How far behind the point the line is followed to check which way it runs right there, in points.
  static let nearPoints = 3.0
  /// The on-screen distance between marks along a line: on the day map, and on the whole-trip map.
  public static let spacingPoints = 90.0
  public static let overviewSpacingPoints = 120.0

  /// One drawn piece of a run, with what it stands for: the way it was travelled when known, and
  /// whether it is a connection without evidence ("미확인").
  public struct Part: Equatable, Sendable {
    public let geometry: [GeoCoordinate]
    public let mode: TravelMode?
    public let faint: Bool
    /// `ownerNamed`: a 기타 move's line (`RecallOtherMode`), which keeps `.unknown` and shows its own mark.
    public init(geometry: [GeoCoordinate], mode: TravelMode? = nil, faint: Bool = false, ownerNamed: Bool = false) {
      self.geometry = geometry
      self.mode = mode == .unknown && !ownerNamed ? nil : mode
      self.faint = faint
    }
  }

  /// How a mark is drawn: an arrowhead in the day's color, a faint arrowhead for a "미확인" part,
  /// or the icon of the way the part was travelled.
  public enum Look: Equatable, Sendable {
    case chevron, faint
    case icon(TravelMode)
    public var isIcon: Bool {
      if case .icon = self { return true }
      return false
    }
  }

  /// One mark along a run: the `index`-th place at the run's spacing, and the part it falls on.
  public struct Mark: Identifiable, Equatable, Sendable {
    public var id: String { direction.id }
    public let direction: RecallRouteDirection
    public let index: Int
    public let mode: TravelMode?
    public let faint: Bool
    /// A run with fewer than three marks does not alternate: only its mark nearest the middle is
    /// the icon, so a short known-mode run still shows its mode.
    public var alternates = true
    /// The mark nearest the middle of a run too short to alternate.
    public var middle = false
    /// Arrows alternate with the part's mode icon: one mark in `iconEvery` is an icon (0: none).
    /// A part without a known mode keeps arrows, and a "미확인" part only faint arrows, so an
    /// unknown connection never looks travelled.
    public func look(iconEvery: Int = 2) -> Look {
      if faint { return .faint }
      guard let mode, iconEvery > 0 else { return .chevron }
      if alternates ? index % iconEvery == iconEvery / 2 : middle { return .icon(mode) }
      return .chevron
    }
  }

  /// Marks at an even on-screen spacing along a whole run, its parts taken one after another: the
  /// distance left over at the end of one part carries into the next, and a jump between parts is
  /// not counted. Mark `k` stands `(k + phase) × spacing` from the run's start, so each mark keeps
  /// its place and id (`id:k`) at a zoom step wherever the camera is. Only marks inside the region
  /// around `center` (0.6 of each span to either side) are made; the run's edges outside it are
  /// clipped away first.
  ///
  /// A run shorter than the spacing but at least `minimumPoints` long gets one mark at its middle;
  /// a shorter one gets none.
  ///
  /// With `halfStep` the marks stand half a spacing further along, at `(k + phase + 0.5) × spacing`,
  /// with ids `id:k+h`: the places to try for a mark that would sit on a pass the other way along the
  /// same road. A run shorter than the spacing has none.
  public static func marks(
    id: String, parts: [Part], center: GeoCoordinate,
    latitudeSpan: Double, longitudeSpan: Double, width: Double, height: Double,
    spacingPoints: Double = spacingPoints, phase: Double = 0.5,
    minimumPoints: Double = arrowheadMinimumPoints, halfStep: Bool = false
  ) throws -> [Mark] {
    guard spacingPoints.isFinite, spacingPoints >= 1, phase.isFinite, (0..<1).contains(phase) else {
      throw LibraryError.temporal(String(localized: "동선 방향 표시의 지도 범위를 확인할 수 없습니다."))
    }
    let run = try Run(id: id, parts: parts, center: center, latitudeSpan: latitudeSpan, longitudeSpan: longitudeSpan,
      width: width, height: height)
    let lines = run.lines, total = run.total, metersPerPixel = run.metersPerPixel
    guard total > 0 else { return [] }
    let halfLatitude = run.halfLatitude, halfLongitude = run.halfLongitude
    let spacing = spacingPoints * metersPerPixel
    if total < spacing {
      guard !halfStep, total >= max(0, minimumPoints) * metersPerPixel else { return [] }
      return try run.mark("\(id):0", index: 0, at: total / 2).map { mark in
        var mark = mark
        mark.alternates = false; mark.middle = true
        return [mark]
      } ?? []
    }
    // Fewer than three marks along the whole run: no alternation, the one nearest the middle is the icon.
    let count = max(1, Int((total / spacing - phase).rounded(.up)))
    let middle = min(count - 1, max(0, Int((total / 2 / spacing - phase).rounded())))
    let place = phase + (halfStep ? 0.5 : 0)
    let low = mercator(center.latitude - halfLatitude), high = mercator(center.latitude + halfLatitude)
    var result: [Mark] = []
    var offset = 0.0
    for (index, line) in lines.enumerated() {
      for segment in line.lengths.indices where line.lengths[segment] > 0 {
        try Task.checkCancellation()
        // Clip the edge to the region in the space the marks interpolate in (longitude and Mercator
        // y, both linear along the drawn edge), so a long edge costs only the marks inside it.
        let a = line.geometry[segment], b = line.geometry[segment + 1]
        let deltaLongitude = wrapped(b.longitude - a.longitude), x = wrapped(a.longitude - center.longitude)
        let y = mercator(a.latitude), deltaY = mercator(b.latitude) - y
        var t0 = 0.0, t1 = 1.0
        // Liang–Barsky: keep the part of 0...1 where p·t ≤ q for each edge of the region.
        func keep(_ p: Double, _ q: Double) -> Bool {
          if p == 0 { return q >= 0 }
          let r = q / p
          if p < 0 { t0 = max(t0, r) } else { t1 = min(t1, r) }
          return t1 >= t0
        }
        guard keep(-deltaLongitude, x + halfLongitude), keep(deltaLongitude, halfLongitude - x),
          keep(-deltaY, y - low), keep(deltaY, high - y)
        else { continue }
        let start = offset + line.starts[segment], length = line.lengths[segment]
        let first = max(0, Int(((start + t0 * length) / spacing - place).rounded(.up)))
        let last = Int(((start + t1 * length) / spacing - place).rounded(.down))
        guard last >= first else { continue }
        for k in first...min(last, first + 10_000) {
          let distance = (Double(k) + place) * spacing
          // Each place belongs to one edge: the one it falls on from its start up to its end.
          guard distance >= start, distance < start + length else { continue }
          guard var made = try run.mark(halfStep ? "\(id):\(k)+h" : "\(id):\(k)", index: k, part: index, at: distance - offset)
          else { continue }
          if count < 3 { made.alternates = false; made.middle = k == middle }
          result.append(made)
        }
      }
      offset += line.total
    }
    return result
  }

  /// One mark at the middle of each stretch of a run travelled one known way (consecutive parts of
  /// the same mode, not "미확인"), with the stretch's length on screen, in points; ids `id:run<i>`.
  /// The whole-trip map shows one mode icon per run there. A stretch shorter than `minimumPoints`,
  /// or whose middle is outside the region, has none.
  public static func middles(
    id: String, parts: [Part], center: GeoCoordinate,
    latitudeSpan: Double, longitudeSpan: Double, width: Double, height: Double,
    minimumPoints: Double = arrowheadMinimumPoints
  ) throws -> [(mark: Mark, points: Double)] {
    let run = try Run(id: id, parts: parts, center: center, latitudeSpan: latitudeSpan, longitudeSpan: longitudeSpan,
      width: width, height: height)
    var stretches: [(mode: TravelMode, lines: [Int])] = []
    for (index, part) in run.parts.enumerated() {
      guard let mode = part.mode, !part.faint else { stretches.append((.unknown, [])); continue }
      if let last = stretches.last, last.mode == mode, !last.lines.isEmpty {
        stretches[stretches.count - 1].lines.append(index)
      } else {
        stretches.append((mode, [index]))
      }
    }
    var result: [(mark: Mark, points: Double)] = []
    for (ordinal, stretch) in stretches.filter({ !$0.lines.isEmpty }).enumerated() {
      let length = stretch.lines.reduce(0) { $0 + run.lines[$1].total }
      guard length > 0, length >= max(0, minimumPoints) * run.metersPerPixel else { continue }
      var remaining = length / 2
      for (position, line) in stretch.lines.enumerated() {
        if remaining <= run.lines[line].total || position == stretch.lines.count - 1 {
          if var made = try run.mark("\(id):run\(ordinal)", index: ordinal, part: line, at: min(remaining, run.lines[line].total)) {
            made.alternates = false; made.middle = true
            result.append((made, length / run.metersPerPixel))
          }
          break
        }
        remaining -= run.lines[line].total
      }
    }
    return result
  }

  /// A run's parts measured for the region around `center`, with the arrow at a place along it.
  private struct Run {
    let lines: [Line]
    let parts: [Part]
    let total: Double
    let metersPerPixel: Double
    let reach: Double
    let center: GeoCoordinate
    let halfLatitude: Double, halfLongitude: Double
    init(id: String, parts: [Part], center: GeoCoordinate, latitudeSpan: Double, longitudeSpan: Double,
      width: Double, height: Double) throws
    {
      guard parts.reduce(0, { $0 + $1.geometry.count }) <= 200_000, latitudeSpan.isFinite, (0...180).contains(latitudeSpan),
        latitudeSpan > 0,
        longitudeSpan.isFinite, (0...360).contains(longitudeSpan), longitudeSpan > 0,
        width.isFinite, height.isFinite, width > 0, height > 0
      else {
        throw LibraryError.temporal(String(localized: "동선 방향 표시의 지도 범위를 확인할 수 없습니다."))
      }
      metersPerPixel = max(0.02, latitudeSpan * .pi / 180 * 6_371_008.8 / height)
      var lines: [Line] = []
      for part in parts where part.geometry.count >= 2 {
        try Task.checkCancellation()
        lines.append(try Line(part.geometry))
      }
      self.lines = lines
      self.parts = parts.filter { $0.geometry.count >= 2 }
      total = lines.reduce(0) { $0 + $1.total }
      reach = reachPoints * metersPerPixel
      self.center = center
      halfLatitude = latitudeSpan * 0.6; halfLongitude = longitudeSpan * 0.6
    }
    /// The mark at `distance` along part `part`, or nil outside the region.
    func mark(_ id: String, index: Int, part: Int, at distance: Double) throws -> Mark? {
      guard let direction = try lines[part].arrow(
        id, at: distance, reach: reach, metersPerPixel: metersPerPixel,
        centerLatitude: center.latitude, centerLongitude: center.longitude,
        halfLatitude: halfLatitude, halfLongitude: halfLongitude)
      else { return nil }
      return Mark(direction: direction, index: index, mode: parts[part].mode, faint: parts[part].faint)
    }
    /// The mark at `distance` along the whole run, its parts taken one after another.
    func mark(_ id: String, index: Int, at distance: Double) throws -> Mark? {
      var remaining = distance
      for (part, line) in lines.enumerated() {
        if remaining <= line.total || part == lines.count - 1 {
          return try mark(id, index: index, part: part, at: min(remaining, line.total))
        }
        remaining -= line.total
      }
      return nil
    }
  }

  /// One part's geometry with the length of each edge and where it starts along the part.
  private struct Line {
    let geometry: [GeoCoordinate]
    let lengths: [Double]
    let starts: [Double]
    let total: Double
    init(_ geometry: [GeoCoordinate]) throws {
      var lengths: [Double] = [], starts: [Double] = []
      var running = 0.0
      for (a, b) in zip(geometry, geometry.dropFirst()) {
        _ = try GeoCoordinate(latitude: a.latitude, longitude: a.longitude)
        _ = try GeoCoordinate(latitude: b.latitude, longitude: b.longitude)
        let length = GeoMath.distance(a, b)
        starts.append(running)
        lengths.append(length)
        running += length
      }
      self.geometry = geometry; self.lengths = lengths; self.starts = starts; total = running
    }
    /// The edge `distance` along the line falls on, past any edges of no length, and how far along it.
    func locate(_ distance: Double) -> (segment: Int, fraction: Double) {
      var low = 0, high = lengths.count - 1
      while low < high {
        let middle = (low + high) / 2
        if starts[middle] + lengths[middle] < distance { low = middle + 1 } else { high = middle }
      }
      var segment = low
      while segment < lengths.count - 1 && lengths[segment] == 0 { segment += 1 }
      guard lengths[segment] > 0 else { return (segment, 1) }
      return (segment, min(1, max(0, (distance - starts[segment]) / lengths[segment])))
    }
    /// The point at `distance` along the line, on the projected straight edges MapPolyline draws.
    func point(at distance: Double) throws -> GeoCoordinate {
      let (segment, fraction) = locate(distance)
      guard lengths[segment] > 0 else { return geometry[segment + 1] }
      return try RecallRouteDirection.along(geometry[segment], geometry[segment + 1], fraction)
    }
    /// The arrow with its point at `distance` (kept far enough from the start for the wings).
    ///
    /// It is aimed along the stretch its wings cover, so short noisy edges cannot turn it, but only
    /// where that stretch runs nearly straight and the same way as the line just behind the point.
    /// Near a turn (a hairpin, an out-and-back) it follows the line right at the point instead.
    func arrow(_ id: String, at distance: Double, reach: Double, metersPerPixel: Double, centerLatitude: Double,
      centerLongitude: Double, halfLatitude: Double, halfLongitude: Double) throws -> RecallRouteDirection?
    {
      let tip = min(total, max(min(reach, total), distance))
      let tipPoint = try point(at: tip)
      func chord(_ back: Double) throws -> Double? {
        let span = min(back, tip)
        guard span > 0 else { return nil }
        let tail = try point(at: tip - span)
        guard GeoMath.distance(tail, tipPoint) >= 0.8 * span else { return nil }
        return RecallRouteDirection.bearing(tail, tipPoint)
      }
      let wide = try chord(reach), near = try chord(nearPoints * metersPerPixel)
      let heading: Double
      if let wide, let near {
        heading = abs(remainder(wide - near, 360)) <= 90 ? wide : near
      } else if let chosen = near ?? wide {
        heading = chosen
      } else {
        let segment = locate(tip).segment
        heading = RecallRouteDirection.bearing(geometry[segment], geometry[segment + 1])
      }
      return try RecallRouteDirection.marker(
        id: id, tip: tipPoint, heading: heading, metersPerPixel: metersPerPixel,
        centerLatitude: centerLatitude, centerLongitude: centerLongitude,
        halfLatitude: halfLatitude, halfLongitude: halfLongitude)
    }
  }

  private static func wrapped(_ longitude: Double) -> Double {
    var value = longitude
    while value > 180 { value -= 360 }
    while value < -180 { value += 360 }
    return value
  }

  /// The point at `fraction` of the projected straight edge from `a` to `b`.
  private static func along(_ a: GeoCoordinate, _ b: GeoCoordinate, _ fraction: Double) throws -> GeoCoordinate {
    let radians = Double.pi / 180
    var deltaLongitude = b.longitude - a.longitude
    while deltaLongitude > 180 { deltaLongitude -= 360 }
    while deltaLongitude < -180 { deltaLongitude += 360 }
    let y1 = mercator(a.latitude), y2 = mercator(b.latitude)
    var longitude = a.longitude + deltaLongitude * fraction
    while longitude > 180 { longitude -= 360 }
    while longitude < -180 { longitude += 360 }
    // MapPolyline uses projected straight edges. Keep arrow tips on those
    // edges rather than introducing a different great-circle decoration.
    return try GeoCoordinate(latitude: atan(sinh(y1 + (y2 - y1) * fraction)) / radians, longitude: longitude)
  }
  private static func mercator(_ latitude: Double) -> Double {
    asinh(tan(min(85.05112878, max(-85.05112878, latitude)) * .pi / 180))
  }

  /// The heading on the map from `a` to `b`, in degrees clockwise from north, along the projected edge.
  private static func bearing(_ a: GeoCoordinate, _ b: GeoCoordinate) -> Double {
    var deltaLongitude = b.longitude - a.longitude
    while deltaLongitude > 180 { deltaLongitude -= 360 }
    while deltaLongitude < -180 { deltaLongitude += 360 }
    return atan2(deltaLongitude * .pi / 180, mercator(b.latitude) - mercator(a.latitude)) * 180 / .pi
  }

  /// One arrowhead with its point at `tip`, aimed along `heading`, or nil when it would be outside the box.
  private static func marker(
    id: String, tip point: GeoCoordinate, heading: Double,
    metersPerPixel: Double, centerLatitude: Double, centerLongitude: Double,
    halfLatitude: Double, halfLongitude: Double
  ) throws -> Self? {
    var dx = point.longitude - centerLongitude
    while dx > 180 { dx -= 360 }
    while dx < -180 { dx += 360 }
    guard abs(point.latitude - centerLatitude) <= halfLatitude, abs(dx) <= halfLongitude
    else { return nil }
    let size = wingPoints * metersPerPixel
    let left = try destination(point, heading: heading + wingAngle, meters: size)
    let right = try destination(point, heading: heading - wingAngle, meters: size)
    let notch = try destination(point, heading: heading + 180, meters: reachPoints * notchShare * metersPerPixel)
    // A decorative arrowhead must never become a world-spanning overlay at
    // the longitude seam. Omit that tiny decoration; retain the route.
    let longitudes = [left.longitude, point.longitude, right.longitude, notch.longitude]
    if (longitudes.max() ?? 0) - (longitudes.min() ?? 0) > 180 { return nil }
    return Self(id: id, coordinate: point, heading: heading, chevron: [left, point, right, notch])
  }
  private static func destination(_ point: GeoCoordinate, heading: Double, meters: Double) throws
    -> GeoCoordinate
  {
    let r = Double.pi / 180
    let angle = meters / 6_371_008.8
    let bearing = heading * r
    let latitude = point.latitude * r
    let lat = asin(
      min(1, max(-1, sin(latitude) * cos(angle) + cos(latitude) * sin(angle) * cos(bearing))))
    var lon =
      (point.longitude * r
        + atan2(sin(bearing) * sin(angle) * cos(latitude), cos(angle) - sin(latitude) * sin(lat)))
      / r
    while lon > 180 { lon -= 360 }
    while lon < -180 { lon += 360 }
    return try GeoCoordinate(latitude: lat / r, longitude: lon)
  }
}
