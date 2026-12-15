import SwiftUI
import MapKit
import JourneyCore

/// Where the map view's points lie on the world while the camera holds still: a point's place is
/// `origin + x·xAxis + y·yAxis` in Web Mercator units of the whole world (0...1 across, y growing
/// southward like the view's). A pointer move is placed with it, without asking the map's proxy.
struct RecallMapScreenPlacement: Equatable {
    let origin: SIMD2<Double>
    let xAxis: SIMD2<Double>
    let yAxis: SIMD2<Double>

    /// From a settled camera: the map rect it shows and the size of the view showing it. Only a map
    /// turned to north and seen from straight above lies evenly in that rect; for any other the
    /// placement is made from the map's own conversions at the next pointer move.
    init?(visible rect: MKMapRect, size: CGSize, heading: Double, pitch: Double) {
        let turn = heading.truncatingRemainder(dividingBy: 360).magnitude
        guard size.width > 0, size.height > 0, rect.size.width > 0, rect.size.height > 0, pitch.magnitude < 0.5,
              min(turn, 360 - turn) < 0.5 else { return nil }
        let world = MKMapSize.world.width
        origin = SIMD2(rect.origin.x / world, rect.origin.y / world)
        xAxis = SIMD2(rect.size.width / world / Double(size.width), 0)
        yAxis = SIMD2(0, rect.size.height / world / Double(size.height))
    }

    /// From three places the map gave: at `point`, `step` points to its right and `step` below it.
    init?(at point: CGPoint, step: Double, here: GeoCoordinate, right: GeoCoordinate, below: GeoCoordinate) {
        guard step > 0 else { return nil }
        func world(_ coordinate: GeoCoordinate) -> SIMD2<Double> {
            let m = RecallLineHitIndex.mercator(coordinate)
            return SIMD2(m.x, m.y)
        }
        // A step across the antimeridian is a small step, not most of the world.
        func across(_ from: SIMD2<Double>, _ to: SIMD2<Double>) -> SIMD2<Double> {
            var d = to - from
            if d.x > 0.5 { d.x -= 1 } else if d.x < -0.5 { d.x += 1 }
            return d
        }
        let center = world(here)
        let xAxis = across(center, world(right)) / step, yAxis = across(center, world(below)) / step
        guard (xAxis.x * yAxis.y - xAxis.y * yAxis.x).magnitude > 0 else { return nil }
        self.xAxis = xAxis; self.yAxis = yAxis
        origin = center - Double(point.x) * xAxis - Double(point.y) * yAxis
    }

    /// The map coordinate under `point`, and how far `reach` screen points go there.
    func place(_ point: CGPoint, reach: Double = 8) -> (coordinate: GeoCoordinate, radius: Double)? {
        let m = origin + Double(point.x) * xAxis + Double(point.y) * yAxis
        guard m.y > 0, m.y < 1 else { return nil }
        let x = m.x - m.x.rounded(.down)
        let latitude = atan(sinh(.pi * (1 - 2 * m.y))) * 180 / .pi
        guard let coordinate = try? GeoCoordinate(latitude: latitude, longitude: x * 360 - 180) else { return nil }
        return (coordinate, reach * (xAxis.x * xAxis.x + xAxis.y * xAxis.y).squareRoot())
    }
}

/// Where a photo's icon is drawn on the map, around the point of its coordinate: it stands on that
/// point (an annotation's bottom anchor), so its middle is above it. A click there is the icon's, and
/// the map's own click leaves it; a click on a line just below the point is the line's.
enum RecallPhotoMarkerArea {
    /// The camera dot (`RecallMapPhotoDot`): a 13-point symbol in 5 points of padding, about 26 across.
    static let dotDiameter: CGFloat = 26
    /// The thumbnail card (`RecallMapPhotoPin`): a 66 by 44 point image and its captions in 5 points of
    /// padding, about 76 across; a place name (up to 110 points) widens it and lengthens it by a line.
    static func cardSize(named: Bool) -> CGSize {
        named ? CGSize(width: 120, height: 104) : CGSize(width: 76, height: 88)
    }
    /// `named`: whether the card shows a place name.
    static func covers(_ tap: CGPoint, markerAt point: CGPoint, thumbnails: Bool, named: Bool = false) -> Bool {
        if thumbnails {
            let card = cardSize(named: named)
            return abs(tap.x - point.x) <= card.width / 2 && tap.y <= point.y && tap.y >= point.y - card.height
        }
        return hypot(tap.x - point.x, tap.y - (point.y - dotDiameter / 2)) <= dotDiameter / 2
    }
}

/// The "N일차" label that follows the pointer over a drawn line. Its state is kept apart from the
/// map view, so a mouse move redraws only the label. Queries are throttled and use a box tree
/// index of the drawn lines, rebuilt only when the lines themselves change.
@MainActor @Observable
final class RecallMapHover {
    enum DayLabels: String {
        case onHover, always
    }
    struct Label: Equatable {
        let dayNumber: Int?
        let point: CGPoint
        /// What the line's transport-mode run covers ("차량 · 14:02–14:40 · 23 km"), when it is part of one.
        var detail: String? = nil
        /// Where several passes run under the pointer (one road gone along more than once): the first
        /// few in time order, one row each, and how many more there are.
        var passes: [Pass] = []
        var more = 0
        var text: String { detail ?? Self.dayText(dayNumber) }
        static func dayText(_ day: Int?) -> String { day.map { String(localized: "\(String(describing: $0))일차") } ?? String(localized: "여러 날 경로") }
    }
    /// One pass of a road under the pointer: a drawn line where it is nearest, or a second stretch of
    /// a line that came back the same way.
    struct Pass: Equatable, Identifiable {
        var id: String { "\(line):\(segment)" }
        let line: String
        let segment: Int
        /// The transport-mode run it belongs to, which a highlight shows whole. Nil where another pass
        /// listed with it is of the same run (an out-and-back walk): then a highlight shows this pass only.
        let run: String?
        let dayNumber: Int?
        /// The hover label's own words for it: its run's ("차량 · 14:02–14:40 · 23 km"), or, without a
        /// run of its own among the passes, its day, time, mode and length ("3일차 10:20–10:45 · 버스 · 3.2 km").
        let text: String
        /// Whether it goes the way of the pass nearest the pointer.
        let forward: Bool
        /// The time of this pass: its line's own time, or for one of several passes of one line, the
        /// part of that time that falls on its part of the line (spread evenly along it).
        let span: DateInterval?
        /// For one of several passes of one line: the points of the line that are this pass.
        var portion: ClosedRange<Int>? = nil
        /// The hover row: its words and which way it went there.
        var row: String { text + (forward ? " →" : " ←") }
    }
    /// How far apart, in points, two passes may run and still be one road: a lane apart (with the
    /// slack of a zoom between two steps) and a little more. A road beside it is not another pass.
    static let sharedGap = RecallLaneLayout.Settings().spacing * 1.2 + 0.5
    /// The passes a label lists before "외 N번".
    static let listedPasses = 4
    /// One drawn line offered to the hit test, with every point of it (not the simplified overlay).
    struct Target {
        let id: String
        let dayNumber: Int?
        let geometry: [GeoCoordinate]
        /// The transport-mode run the line belongs to, and what its label says.
        var run: (id: String, detail: String)? = nil
        /// The time the line covers, which names the "?" hops it lies on.
        var span: DateInterval? = nil
        /// How it was travelled, in the label's words ("버스"), and the time zone its times are told in.
        var mode: String? = nil
        var zoneID: String? = nil
        /// The lanes it is drawn in (their layout's key), so the index follows a new layout.
        var lanes: Int? = nil
    }
    /// What the label tells of one drawn line.
    struct LineInfo {
        var run: (id: String, detail: String)?
        /// The time the line stands for when naming "?" hops: its run's whole time, or its own.
        var hopSpan: DateInterval?
        /// Its own time.
        var span: DateInterval?
        var mode: String?
        var zoneID: String?
        var geometry: [GeoCoordinate]
    }
    private(set) var label: Label?
    /// The transport-mode run under the pointer. It changes only when the pointer moves onto another
    /// run, so the map redraws its highlight then and not on every move.
    private(set) var hoveredRun: String?
    /// The day map's "?" hops under the pointer: those the hovered line, or its whole run, covers in
    /// time. It changes only when the pointer reaches another hop, so moving across photo links
    /// (lines of no run) does not redraw the map.
    private(set) var hoveredHops: [String] = []
    /// The pass a row of the click menu points at, highlighted like the pointed run.
    private(set) var menuPass: Pass?
    @ObservationIgnored private var passMenu: RecallPassMenu?
    @ObservationIgnored private var menuGlow: Task<Void, Never>?
    @ObservationIgnored private var lines: [String: LineInfo] = [:]
    @ObservationIgnored private var hops: [RecallUnknownHops.Badge] = []
    /// The time of the line or run under the pointer, kept so new hops can be matched to it at once.
    @ObservationIgnored private var hitSpan: DateInterval?
    @ObservationIgnored private var index: RecallLineHitIndex?
    @ObservationIgnored private var signature: Int?
    @ObservationIgnored private var pointer: CGPoint?
    /// Where on the display the pointer was when `pointer` was taken. A drag moves the pointer
    /// without a pointer move reaching here, and `pointer` is then no longer where it rests.
    @ObservationIgnored private var pointerOnDisplay: CGPoint?
    /// The mouse as the system reports it: whether a button is down and where the pointer is on the
    /// display. Tests give a fixed one so a hand on the real mouse cannot change what they see.
    @ObservationIgnored var mouse: () -> (buttonDown: Bool, onDisplay: CGPoint) = { (NSEvent.pressedMouseButtons != 0, NSEvent.mouseLocation) }
    /// Where the view's points lie on the world for the camera shown; nil until that is known.
    @ObservationIgnored private var placement: RecallMapScreenPlacement?
    @ObservationIgnored private(set) var size: CGSize = .zero
    /// The last settled camera's map rect, whether the camera has moved on from it since, and when
    /// it was last reported moving.
    @ObservationIgnored private var settled: MKMapRect?
    @ObservationIgnored private var cameraIsMoving = false
    @ObservationIgnored private var movedAt: TimeInterval = 0
    @ObservationIgnored private var worker: Task<Void, Never>?

    /// A cheap identity of the drawn lines (each line's id and the ends and size of its geometry), so
    /// the index is rebuilt only when a line really changed and a redraw costs no pass over the points.
    static func signature(_ targets: [Target]) -> Int {
        var hasher = Hasher()
        for target in targets {
            hasher.combine(target.id); hasher.combine(RecallMapPresentation.fingerprint(target.geometry))
            hasher.combine(target.run?.id); hasher.combine(target.run?.detail)
            hasher.combine(target.span?.start); hasher.combine(target.span?.end)
            hasher.combine(target.mode); hasher.combine(target.zoneID); hasher.combine(target.lanes)
        }
        return hasher.finalize()
    }

    /// Run from `.task(id: signature)`: a newer set of lines cancels this one. A burst of changes
    /// (directions arriving one by one) is waited out first, and a cancelled build stops working.
    func rebuild(_ targets: [Target]) async {
        let signature = Self.signature(targets)
        guard signature != self.signature else { return }
        do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
        let indexed = targets.map { RecallLineHitIndex.Line(id: $0.id, dayNumber: $0.dayNumber, geometry: $0.geometry) }
        let build = Task.detached(priority: .utility) { try RecallLineHitIndex(lines: indexed) }
        let built = await withTaskCancellationHandler { try? await build.value } onCancel: { build.cancel() }
        guard let built, !Task.isCancelled else { return }
        index = built
        self.lines = Self.tables(targets)
        self.signature = signature
        clearHit()
    }

    /// Called for every pointer move. The lookup runs at most every 60 ms on the latest point and
    /// places it on the map with `placement`, which is plain arithmetic.
    ///
    /// `resolve` asks the map's proxy, and only while the placement for the camera shown is not known
    /// (the first move, a resized view, a turned or tilted map): once per camera, not per move. It is
    /// asked here, while SwiftUI hands over the move, never from the throttled lookup: asked from a
    /// task, the proxy makes SwiftUI bring the whole window up to date then, and with both trip maps
    /// on screen that update could keep restarting and hold the main thread at full load.
    func move(to point: CGPoint, resolve: (CGPoint) -> RecallMapScreenPlacement?) {
        // While the owner drags the map the pointer sweeps across lines; naming each would redraw the
        // whole map mid-drag. The label waits until the button is up.
        let mouse = mouse()
        if mouse.buttonDown {
            pointer = nil
            clearHit()
            return
        }
        pointer = point
        pointerOnDisplay = mouse.onDisplay
        // The map is moving under the pointer: what is under it is looked up once it settles. A camera
        // reported moving and then still for a while has settled without saying so.
        if cameraIsMoving, ProcessInfo.processInfo.systemUptime - movedAt > 0.5 { cameraIsMoving = false; placement = nil }
        guard !cameraIsMoving else { return }
        if placement == nil { placement = resolve(point) }
        guard worker == nil else { return }
        worker = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard let self, !Task.isCancelled else { return }
            self.worker = nil
            self.lookUp()
        }
    }

    func end() {
        worker?.cancel(); worker = nil
        pointer = nil
        clearHit()
    }

    /// The map view's size. At another size the same camera shows the world at other points.
    func resize(to size: CGSize) {
        guard size != self.size else { return }
        self.size = size
        placement = nil
    }

    /// The camera is moving (a wheel zoom, a drag's glide, a fit): the label no longer names what is
    /// under the pointer and goes until the camera settles. A report of the settled camera itself is
    /// not a move.
    func cameraMoving(_ rect: MKMapRect) {
        if let settled, MKMapRectEqualToRect(settled, rect) { return }
        cameraIsMoving = true
        movedAt = ProcessInfo.processInfo.systemUptime
        placement = nil
        worker?.cancel(); worker = nil
        // The label and the hops go; the pointed run keeps its wide highlight through the move, so a
        // wheel zoom over a line does not take its overlays away and put them back.
        if label != nil { label = nil }
        hitSpan = nil
        if !hoveredHops.isEmpty { hoveredHops = [] }
    }

    /// The camera settled. A wheel zoom sends no pointer move, so what is under a resting pointer is
    /// looked up again where it rests, at once. After a drag the pointer rests somewhere this has not
    /// been told of: nothing is named until it moves again.
    func cameraSettled(_ rect: MKMapRect, heading: Double, pitch: Double) {
        settled = rect
        cameraIsMoving = false
        placement = RecallMapScreenPlacement(visible: rect, size: size, heading: heading, pitch: pitch)
        guard pointer != nil else { clearHit(); return }
        worker?.cancel(); worker = nil
        let mouse = mouse()
        guard placement != nil, !mouse.buttonDown, mouse.onDisplay == pointerOnDisplay else {
            pointer = nil
            clearHit()
            return
        }
        lookUp()
    }

    /// Each line's run, its own time and the time it stands for in the "?" hops: a line of a run
    /// stands for the whole run's time there, a line of no run for its own.
    static func tables(_ targets: [Target]) -> [String: LineInfo] {
        var runSpans: [String: DateInterval] = [:]
        for target in targets { if let run = target.run, let span = target.span { runSpans[run.id] = runSpans[run.id].map { DateInterval(start: min($0.start, span.start), end: max($0.end, span.end)) } ?? span } }
        return Dictionary(targets.map { target in
            (target.id, LineInfo(run: target.run, hopSpan: target.run.flatMap { runSpans[$0.id] } ?? target.span, span: target.span,
                mode: target.mode, zoneID: target.zoneID, geometry: target.geometry))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The passes under the pointer, from the index's hits (nearest first): the nearest stays first,
    /// and the rest say which way they went beside it. Only lines that run along the nearest one count
    /// (a crossing road, or the next line beginning where one ends, is not another pass), each within
    /// a lane of a pass already counted (`sharedGap`, in points of `pointSize` Mercator units), so a
    /// road beside this one is not another pass. Two lines of one run that meet under the pointer going
    /// the same way are one pass, and so are two lines of one time (a recorded track and its route).
    static func passes(_ hits: [RecallLineHitIndex.PassHit], lines: [String: LineInfo], pointSize: Double) -> [Pass] {
        guard let nearest = hits.first else { return [] }
        var kept: [RecallLineHitIndex.PassHit] = [nearest]
        var waiting = hits.dropFirst().filter { $0.alongside(nearest) && !$0.atEnd }
        func sameTime(_ a: RecallLineHitIndex.PassHit, _ b: RecallLineHitIndex.PassHit) -> Bool {
            guard a.id != b.id, let x = lines[a.id]?.span, let y = lines[b.id]?.span else { return false }
            return max(x.start, y.start) < min(x.end, y.end) || x == y
        }
        var grew = true
        while grew {
            grew = false
            guard let index = waiting.firstIndex(where: { hit in kept.contains { hit.gap(to: $0) <= sharedGap * pointSize } }) else { break }
            let hit = waiting.remove(at: index)
            grew = true
            let run = lines[hit.id]?.run?.id
            let joined = kept.contains { other in
                other.id != hit.id && run != nil && lines[other.id]?.run?.id == run && hit.sameWay(as: other)
            }
            if !joined, !kept.contains(where: { sameTime(hit, $0) }) { kept.append(hit) }
        }
        // Several passes of one line (it came back this way): each is its part of the line, split
        // halfway between where they are nearest, with that part's share of the line's time.
        var segmentsOfLine: [String: [Int]] = [:]
        for hit in kept { segmentsOfLine[hit.id, default: []].append(hit.segment) }
        var passesOfRun: [String: Int] = [:]
        for hit in kept { if let run = lines[hit.id]?.run?.id { passesOfRun[run, default: 0] += 1 } }
        return kept.map { hit in
            let info = lines[hit.id]
            var span = info?.span, portion: ClosedRange<Int>?, metres: Double?
            // Only a road gone along more than once lists its passes, and needs their lengths and parts.
            if kept.count > 1, let info, info.geometry.count >= 2 {
                var along = [0.0]
                for (a, b) in zip(info.geometry, info.geometry.dropFirst()) { along.append(along[along.count - 1] + GeoMath.distance(a, b)) }
                let last = info.geometry.count - 1
                metres = along[last]
                if let segments = segmentsOfLine[hit.id]?.sorted(), segments.count > 1, let k = segments.firstIndex(of: hit.segment) {
                    let from = k == 0 ? 0 : min(last, (segments[k - 1] + segments[k] + 1) / 2)
                    let to = k == segments.count - 1 ? last : min(last, (segments[k] + segments[k + 1] + 1) / 2)
                    portion = from...max(from, to)
                    metres = along[max(from, to)] - along[from]
                    if let whole = info.span, along[last] > 0 {
                        func time(_ vertex: Int) -> Date { whole.start.addingTimeInterval(whole.duration * along[vertex] / along[last]) }
                        span = DateInterval(start: time(from), end: time(max(from, to)))
                    }
                }
            }
            // A run listed once speaks for its pass; a run gone along twice, or no run, gives the pass's own words.
            let own = info?.run.map { passesOfRun[$0.id, default: 0] > 1 } ?? true
            let text = !own ? info?.run?.detail ?? "" : words(day: hit.dayNumber, span: span, mode: info?.mode, metres: metres, zoneID: info?.zoneID)
            return Pass(line: hit.id, segment: hit.segment, run: own ? nil : info?.run?.id, dayNumber: hit.dayNumber,
                text: text, forward: hit.sameWay(as: nearest), span: span, portion: portion)
        }
    }

    /// The piece of a joined line a click on `pass` opens (`RecallLinePiece`): the one nearest the click,
    /// at `place` (its coordinate, and how far a lane apart is there in Mercator units). Where the line
    /// comes back along itself, its passes are drawn a lane apart and their pieces lie on one road: the
    /// pass's place along the drawn line `geometry` (by length, not by time) tells them apart.
    static func piece(of pass: Pass, pieces: [RecallLinePiece], geometry: [GeoCoordinate],
        at place: (coordinate: GeoCoordinate, radius: Double)) -> RecallLinePiece? {
        guard pass.portion != nil else { return RecallLineHitIndex.nearestPiece(pieces, to: place.coordinate) }
        return RecallLineHitIndex.nearestPiece(pieces, to: place.coordinate, tolerance: place.radius,
            along: RecallLineHitIndex.fraction(atSegment: pass.segment, of: geometry))
    }

    /// A pass's own words: "3일차 10:20–10:45 · 버스 · 3.2 km".
    static func words(day: Int?, span: DateInterval?, mode: String?, metres: Double?, zoneID: String?) -> String {
        var head = Label.dayText(day)
        if let span {
            let zone = zoneID ?? TimeZone.current.identifier
            head += " " + RecallText.time(span.start, zoneID: zone) + (span.duration >= 60 ? "–" + RecallText.time(span.end, zoneID: zone) : "")
        }
        return ([head] + [mode, metres.flatMap { $0 >= 1 ? RecallStageText.distance($0) : nil }].compactMap { $0 }).joined(separator: " · ")
    }

    /// The rows a label or the click menu lists: in the order of their own times.
    static func inTimeOrder(_ passes: [Pass]) -> [Pass] {
        passes.enumerated().sorted { a, b in
            (a.element.span?.start ?? .distantFuture, a.element.line, a.element.segment, a.offset) < (b.element.span?.start ?? .distantFuture, b.element.line, b.element.segment, b.offset)
        }.map(\.element)
    }

    private func lookUp() {
        guard let pointer, let index, let place = placement?.place(pointer) else {
            clearHit()
            return
        }
        let passes = Self.passes(index.hits(near: place.coordinate, radius: place.radius), lines: lines, pointSize: place.radius / 8)
        guard let hit = passes.first else {
            clearHit()
            return
        }
        let run = lines[hit.line]?.run
        var next = Label(dayNumber: hit.dayNumber, point: pointer, detail: run?.detail)
        if passes.count > 1 {
            next.passes = Array(Self.inTimeOrder(passes).prefix(Self.listedPasses))
            next.more = max(0, passes.count - Self.listedPasses)
        }
        if label != next { label = next }
        if hoveredRun != run?.id { hoveredRun = run?.id }
        hitSpan = lines[hit.line]?.hopSpan
        matchHops()
    }

    /// The "?" hops the day map can show (none on the whole-trip map), matched to what is under the
    /// pointer from now on.
    func showHops(_ badges: [RecallUnknownHops.Badge]) {
        hops = badges
        matchHops()
    }

    private func matchHops() {
        let ids = hops.isEmpty || hitSpan == nil ? [] : Self.hopBadges(hops, hovered: hitSpan, pointed: nil).map(\.id)
        if hoveredHops != ids { hoveredHops = ids }
    }

    private func clearHit() {
        if label != nil { label = nil }
        if hoveredRun != nil { hoveredRun = nil }
        hitSpan = nil
        if !hoveredHops.isEmpty { hoveredHops = [] }
    }

    /// The "?" badges a day map shows: only the hops under the pointer. `hovered` is the time the
    /// hovered line or its run covers, and `pointed` the badge the pointer rests on, which stays while
    /// the pointer is on it. The whole-trip map passes neither and shows none.
    static func hopBadges(_ badges: [RecallUnknownHops.Badge], hovered: DateInterval?, pointed: String?) -> [RecallUnknownHops.Badge] {
        guard hovered != nil || pointed != nil else { return [] }
        return badges.filter { badge in badge.id == pointed || hovered.map { covers($0, badge) } == true }
    }
    static func covers(_ hovered: DateInterval, _ badge: RecallUnknownHops.Badge) -> Bool {
        // A line drawn at one instant still names the hop it lies in.
        hovered.duration == 0
            ? badge.start <= hovered.start && hovered.start <= badge.end
            : badge.start < hovered.end && badge.end > hovered.start
    }

    /// Every pass a click at `point` lands on, nearest first. The label's index is used when it was
    /// built from these lines; while the lines keep changing (directions arriving) it may still be
    /// building, and the lines on the map now are indexed for this click.
    func passes(at point: CGPoint, among targets: [Target], resolve: (CGPoint) -> RecallMapScreenPlacement?) -> [Pass] {
        guard let place = resolve(point)?.place(point) else { return [] }
        if let index, signature == Self.signature(targets) {
            return Self.passes(index.hits(near: place.coordinate, radius: place.radius), lines: lines, pointSize: place.radius / 8)
        }
        // While a save redraws the lines the index is a moment behind: the lines move little meanwhile, so the
        // last index answers the click at once instead of a new one being built for it on the main thread.
        // Only lines still drawn answer, on the day they are drawn on: a line taken away meanwhile never does.
        if let index {
            let drawn = Dictionary(targets.map { ($0.id, $0.dayNumber) }, uniquingKeysWith: { first, _ in first })
            let found = Self.passes(index.hits(near: place.coordinate, radius: place.radius), lines: lines, pointSize: place.radius / 8)
                .filter { pass in drawn[pass.line].map { $0 == pass.dayNumber } ?? false }
            if !found.isEmpty { return found }
        }
        let indexed = targets.map { RecallLineHitIndex.Line(id: $0.id, dayNumber: $0.dayNumber, geometry: $0.geometry) }
        guard let built = try? RecallLineHitIndex(lines: indexed) else { return [] }
        return Self.passes(built.hits(near: place.coordinate, radius: place.radius), lines: Self.tables(targets), pointSize: place.radius / 8)
    }

    /// The passes under a click, as a menu at the pointer in time order. The row the pointer is on
    /// highlights its pass; choosing a row does `choose` with it and keeps its highlight a moment,
    /// for a map that does not redraw while a menu is open.
    func popUpMenu(_ passes: [Pass], choose: @escaping @MainActor (Pass) -> Void) {
        let rows = Self.inTimeOrder(passes)
        let menu = RecallPassMenu(rows, highlight: { [weak self] pass in
            guard let self else { return }
            self.menuGlow?.cancel(); self.menuGlow = nil
            if self.menuPass != pass { self.menuPass = pass }
        }, choose: { [weak self] pass in
            choose(pass)
            guard let self else { return }
            self.menuPass = pass
            self.menuGlow?.cancel()
            self.menuGlow = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, self.menuPass == pass else { return }
                self.menuPass = nil
            }
        })
        passMenu = menu
        menu.popUp()
        passMenu = nil
    }

    /// Where the view's points lie on the world, from the map's proxy: three conversions around `point`.
    static func resolver(_ proxy: MapProxy, step: CGFloat = 8) -> (CGPoint) -> RecallMapScreenPlacement? {
        { point in
            func coordinate(_ at: CGPoint) -> GeoCoordinate? {
                proxy.convert(at, from: .local).flatMap { try? GeoCoordinate(latitude: $0.latitude, longitude: $0.longitude) }
            }
            guard let here = coordinate(point), let right = coordinate(CGPoint(x: point.x + step, y: point.y)),
                  let below = coordinate(CGPoint(x: point.x, y: point.y + step)) else { return nil }
            return RecallMapScreenPlacement(at: point, step: Double(step), here: here, right: right, below: below)
        }
    }
}

/// The click menu of the passes under the pointer: one row per pass in the hover row's words, with
/// its day's colour. The row under the pointer is reported as it changes, and once more as nil when
/// the menu closes without a choice.
@MainActor final class RecallPassMenu: NSObject, NSMenuDelegate {
    private let rows: [RecallMapHover.Pass]
    private let highlight: @MainActor (RecallMapHover.Pass?) -> Void
    private let choose: @MainActor (RecallMapHover.Pass) -> Void
    private var chosen = false

    init(_ rows: [RecallMapHover.Pass], highlight: @escaping @MainActor (RecallMapHover.Pass?) -> Void, choose: @escaping @MainActor (RecallMapHover.Pass) -> Void) {
        self.rows = rows; self.highlight = highlight; self.choose = choose
    }

    func popUp() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        for (index, pass) in rows.enumerated() {
            let item = NSMenuItem(title: pass.row, action: #selector(fire(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            let colour = NSColor(RecallMapStyle.color(day: pass.dayNumber))
            item.image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [colour])))
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    @objc private func fire(_ item: NSMenuItem) {
        guard rows.indices.contains(item.tag) else { return }
        chosen = true
        choose(rows[item.tag])
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        highlight(item.flatMap { rows.indices.contains($0.tag) ? rows[$0.tag] : nil })
    }

    func menuDidClose(_ menu: NSMenu) {
        // The chosen row's action may come after the menu closes; only a menu left without a choice clears.
        DispatchQueue.main.async { [self] in if !chosen { highlight(nil) } }
    }
}

/// The label itself, drawn over the map beside the pointer. It never takes a click. Over a road
/// gone along more than once it lists the passes there, one row each.
struct RecallMapHoverLabel: View {
    let hover: RecallMapHover
    var body: some View {
        if let label = hover.label, !label.passes.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(label.passes) { pass in
                    HStack(spacing: 5) {
                        Circle().fill(RecallMapStyle.color(day: pass.dayNumber)).frame(width: 7, height: 7)
                        Text(pass.row)
                    }
                }
                if label.more > 0 { Text("외 \(label.more)번").foregroundStyle(.secondary) }
            }
            .font(ArchiveFont.caption)
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.background, in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).stroke(.separator, lineWidth: 1) }
            .fixedSize()
            // Below and to the right of the pointer, like a tooltip, so the rows never cover the road.
            .offset(x: label.point.x + 14, y: label.point.y + 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else if let label = hover.label {
            Text(label.text)
                .font(ArchiveFont.caption)
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(.background, in: .capsule)
                .overlay { Capsule().stroke(RecallMapStyle.color(day: label.dayNumber), lineWidth: 1.5) }
                .fixedSize()
                .position(x: label.point.x + 36, y: max(14, label.point.y - 18))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
