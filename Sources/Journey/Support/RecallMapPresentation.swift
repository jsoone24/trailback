import SwiftUI
import MapKit
import JourneyCore

@MainActor @Observable
final class RecallMapPresentation {
    var camera: MapCameraPosition = .automatic
    var initializedTripID: UUID?
    var initializedDayID: String?
    /// The settled camera, taken in steps: what the map lays its marks out and simplifies its lines
    /// for. A gesture publishes nothing while it lasts, and nothing at all when it ends within the
    /// same steps, so a small pan or zoom redraws no map content.
    private(set) var projection: RecallMapProjection?
    /// A settled camera whose marks are still being laid out. Only the small view that lays them out
    /// reads it; `show` then publishes it with those marks, in one update of the map. A map with no
    /// such view never moves it on, and draws nothing that follows the camera.
    private(set) var settlingProjection: RecallMapProjection?
    /// The exact region MapKit last reported. Not observed: the map's content follows `projection`.
    @ObservationIgnored private var latestRegion: MKCoordinateRegion?
    /// The area on screen as MapKit last reported it, for a place search to rank what is near it first.
    var reportedRegion: MKCoordinateRegion? { pendingRegion ?? latestRegion }
    @ObservationIgnored private var settle: Task<Void, Never>?
    /// When the app itself last moved the camera (fit, zoom buttons, focus). The camera MapKit
    /// reports next is taken at once, without waiting for a gesture to settle.
    @ObservationIgnored private var requestedMove: Date?
    /// When the app last framed the map on a rectangle and published the region MapKit will report for
    /// it (`fit`); nil once MapKit has reported, or after any other move, whose published region is an
    /// estimate MapKit's report replaces.
    @ObservationIgnored private var publishedFit: Date?
    @ObservationIgnored private(set) var viewportCamera: MapCamera?
    /// Which way the map is turned, in whole degrees clockwise from north. Marks that stand upright
    /// on the screen and point along a line follow it. Only a rotation changes it, so a pan or a zoom
    /// still redraws nothing.
    private(set) var heading = 0.0
    private(set) var canZoom = false
    var viewportSize = CGSize(width: 640, height: 300)
    @ObservationIgnored private var pendingRegion: MKCoordinateRegion?
    @ObservationIgnored private var pendingViewportSize: CGSize?
    /// The map type the owner chose, kept across launches like the other display choices.
    var satellite: Bool { didSet { save(satellite,key:"satellite") } }
    var photoDisplay: RecallMapPhotoDisplay { didSet { save(photoDisplay.rawValue,key:"photos") } }
    var showsPlaces: Bool { didSet { save(showsPlaces,key:"places") } }
    var showsDirectionArrows: Bool { didSet { save(showsDirectionArrows,key:"directions") } }
    var dayFilters: [String:[String]] { didSet { save(dayFilters,key:"days") } }
    @ObservationIgnored private let preferenceKey: String?
    @ObservationIgnored private let defaults: UserDefaults
    /// Where each trip's map was left, so a trip opens again as the owner left it.
    @ObservationIgnored private let memory: RecallTripViews?
    @ObservationIgnored private let isOverview: Bool
    /// The last move the app made framed the whole trip or day: the camera it settles on is not the
    /// owner's, and is not remembered, however late or often MapKit reports it.
    @ObservationIgnored private var framedScope = false
    /// The camera that framing settled on, once reported. A report of another camera is the owner's.
    @ObservationIgnored private var framedPose: MapCamera?
    /// What the last framing of the whole trip or day framed, to frame it again at another size.
    @ObservationIgnored private var framedRequest: (coordinates: [GeoCoordinate], margin: Double)?
    /// What to put back when the map takes its new size, for a moment after the map arrangement changed.
    @ObservationIgnored private var reframe: (kind: Reframe, until: Date)?
    /// When the map was last moved for its new arrangement. A move reported well after that is the owner's.
    @ObservationIgnored private var reframedAt: Date?
    /// The area the map was last asked to show for another arrangement, until MapKit reports the camera
    /// it settled on. A map hidden meanwhile reports none, and shows this area when it comes back.
    @ObservationIgnored private var keptArea: MKMapRect?
    private enum Reframe { case area(MKMapRect), scope([GeoCoordinate], margin: Double) }
    /// The recorded track is the observed line: drawn unless the owner turns it off.
    var showsLocationSamples: Bool { didSet { save(showsLocationSamples,key:"track") } }
    var timeFilter = false
    var cursorSeconds = 0.0
    var fitRequest = 0
    /// True while the map was opened before any location was available to fit.
    @ObservationIgnored private(set) var awaitsFirstFit = false
    // Display-only projections belong to a retained map generation, not a resize frame.
    @ObservationIgnored private var projectedGeneration: UInt64?
    /// Drawn lines are kept by their content, not by the map generation: a data refresh that leaves a
    /// line unchanged hands the map the same points, so it does not simplify every line again.
    @ObservationIgnored private var polylines: [String: RetainedLine] = [:]
    @ObservationIgnored private var retiredPolylines: [String: RetainedLine] = [:]
    /// Each line's last drawn shape (the points after simplifying) and those points, by line.
    @ObservationIgnored private var shownShapes: [String: (shape: Int, line: [CLLocationCoordinate2D])] = [:]
    @ObservationIgnored private var simplifiedSets: [String: (signature: Int, tolerance: Double)] = [:]
    private struct RetainedLine { let fingerprint: Int; let signature: Int; let shape: Int; let line: [CLLocationCoordinate2D] }
    /// Values derived from the trip's data, kept until that data changes (a new map generation). A
    /// full cache lets go of the value read longest ago, so a day switch keeps the whole trip's values.
    @ObservationIgnored private var coordinateSets = RecallMapCache<[GeoCoordinate]>(capacity: 4)
    @ObservationIgnored private var connectorSets = RecallMapCache<[RecallConnector]>(capacity: 8)
    /// Links being made away from the main actor, by key; `awaited` while a map waits to draw them.
    @ObservationIgnored private var connectorWork: [String: (task: Task<Void, Never>, awaited: Bool)] = [:]
    /// The links each map (`family`) drew last, drawn on while the links of the day shown are made.
    @ObservationIgnored private var latestConnectors: [String: (key: String, lines: [RecallConnector])] = [:]
    /// Changes when links a map waits for land.
    private(set) var connectorRevision = 0
    @ObservationIgnored private var valueSets = RecallMapCache<Any>(capacity: 48)
    /// The photo estimates and what they are made from, kept across map generations: their keys name
    /// everything they are made from, and a change of the map's other data (train rides, bus names,
    /// landmarks, the airports) leaves them be.
    @ObservationIgnored private var estimateSets = RecallMapCache<Any>(capacity: 16)
    /// Each drawn line's parts for the line window it was cut for (`clippedLine`), by line.
    @ObservationIgnored private var clippedLines: [String: ClippedLine] = [:]
    @ObservationIgnored private var retiredClippedLines: [String: ClippedLine] = [:]
    private struct ClippedLine { let points: [CLLocationCoordinate2D]; let window: RecallMapWindow?; let parts: [[CLLocationCoordinate2D]] }
    /// Lanes of passes along one road, by the lines and the zoom step they were laid out for (with
    /// the lines' key). Kept across data refreshes that leave the lines alone; a few zoom steps are
    /// kept to go back to. Laid out away from the main actor; `laneRevision` changes when a layout lands.
    @ObservationIgnored private var laneSets: [Int: (lines: Int, lanes: [String: [GeoCoordinate]])] = [:]
    /// The key of the lanes last laid out, for the lines they were laid out for.
    @ObservationIgnored private var latestLanes: (lines: Int, key: Int)?
    @ObservationIgnored private var laneWork: [Int: Task<Void, Never>] = [:]
    private(set) var laneRevision = 0

    init(preferenceKey: String? = nil, defaults: UserDefaults = .standard, memory: RecallTripViews? = nil, overview: Bool = false) {
        self.preferenceKey=preferenceKey;self.defaults=defaults;self.memory=memory;isOverview=overview
        photoDisplay = RecallMapPhotoDisplay(stored: preferenceKey.flatMap { defaults.string(forKey:"\($0).photos") })
        showsPlaces = preferenceKey.flatMap { defaults.object(forKey:"\($0).places") as? Bool } ?? true
        showsDirectionArrows = preferenceKey.flatMap { defaults.object(forKey:"\($0).directions") as? Bool } ?? true
        dayFilters = preferenceKey.flatMap { defaults.dictionary(forKey:"\($0).days") as? [String:[String]] } ?? [:]
        showsLocationSamples = preferenceKey.flatMap { defaults.object(forKey:"\($0).track") as? Bool } ?? true
        satellite = preferenceKey.flatMap { defaults.object(forKey:"\($0).satellite") as? Bool } ?? false
    }
    func includedDays(tripID: UUID) -> Set<String>? { dayFilters[tripID.uuidString].map(Set.init) }
    func setIncludedDays(_ included: Set<String>?, tripID: UUID) { dayFilters[tripID.uuidString] = included.map { $0.sorted() } }
    private func save(_ value: Any,key: String) {
        if let preferenceKey { defaults.set(value,forKey:"\(preferenceKey).\(key)") }
    }

    /// A day change is navigation; selecting a photo is a focus change. Keep the
    /// overview independent and never refit merely because its view reappeared.
    /// A trip opened again (after a relaunch or another trip) shows the day map's camera the owner left it
    /// with; a day chosen within the trip is framed whole (choosing it let go of the remembered camera).
    /// The whole-trip map always opens on the whole trip.
    /// `animated`: the camera eases to the new day when that day lies near the camera shown, and
    /// jumps when it is far (or when the owner asked for less motion and the caller passes false).
    @discardableResult func activate(tripID: UUID, dayID: String, overview: Bool, coordinates: [GeoCoordinate], animated: Bool = false) -> Bool {
        guard initializedTripID != tripID || (!overview && initializedDayID != dayID) else { retainCamera();return false }
        initializedTripID = tripID; initializedDayID = dayID
        // Another trip opens on its own view: a look held on the last one has nothing to go back to.
        held = nil
        if !isOverview, let pose = memory?.camera(tripID: tripID, dayID: dayID) {
            awaitsFirstFit = false
            restore(pose, animated: animated && isNear(pose.centerCoordinate, span: pose.distance))
            return true
        }
        awaitsFirstFit = coordinates.isEmpty
        fitScope(coordinates, animated: animated)
        return true
    }

    /// Whether a camera over `center`, `span` metres across, is close enough to the camera shown to
    /// ease to: within a few of the larger of the two views. A day across the world jumps.
    private func isNear(_ center: CLLocationCoordinate2D, span: Double) -> Bool {
        guard let shown = viewportCamera, shown.distance.isFinite, span.isFinite else { return false }
        let apart = MKMapPoint(shown.centerCoordinate).distance(to: MKMapPoint(center))
        return apart <= 4 * max(shown.distance, span)
    }

    /// Whether the whole screen shown now lies inside `next`'s line window, the area its lines are
    /// cut to (`RecallMapProjection.lineWindow`).
    private func shownWithin(_ next: RecallMapProjection?) -> Bool {
        guard let window = next?.lineWindow, let shown = projection?.screen else { return false }
        let south = max(-90, shown.latitude - shown.latitudeSpan / 2), north = min(90, shown.latitude + shown.latitudeSpan / 2)
        let west = shown.longitude - shown.longitudeSpan / 2, east = shown.longitude + shown.longitudeSpan / 2
        func wrapped(_ longitude: Double) -> Double {
            let value = (longitude + 180).truncatingRemainder(dividingBy: 360)
            return (value < 0 ? value + 360 : value) - 180
        }
        return [(south, west), (south, east), (north, west), (north, east), (shown.latitude, shown.longitude)].allSatisfy { corner in
            (try? GeoCoordinate(latitude: corner.0, longitude: wrapped(corner.1))).map(window.contains) ?? false
        }
    }

    /// Frames the whole trip or day, as it opens. The owner's own camera there is let go.
    func fitScope(_ coordinates: [GeoCoordinate], force: Bool = true, margin: Double = RecallMapStyle.fitMargin, animated: Bool = false) {
        // A fit MapKit already shows reports nothing, so the owner's next move must count.
        framedScope = fit(coordinates, force: force, margin: margin, animated: animated)
        framedRequest = (coordinates, margin)
        if !isOverview, let initializedTripID { memory?.keep(nil, tripID: initializedTripID, dayID: initializedDayID) }
    }

    func recordCamera(_ camera: MapCamera, region: MKCoordinateRegion, tripID: UUID? = nil, dayID: String? = nil,
                      deferProjection: Bool = false) {
        if let tripID,initializedTripID != tripID { return }
        if let dayID,initializedDayID != dayID { return }
        if camera.distance.isFinite, camera.distance > 0 {
            viewportCamera = camera
            keptArea = nil
            if !canZoom { canZoom = true }
            turn(to: camera.heading)
            // Kept in memory only; written once the map has been still for a moment.
            if framedScope, framedPose.map({ Self.samePose($0, camera) }) ?? true {
                if framedPose == nil { framedPose = camera }
            } else if let initializedTripID {
                framedScope = false; framedPose = nil
                // The owner moved the map after it took its new arrangement: a later size keeps their move.
                if let reframedAt, Date().timeIntervalSince(reframedAt) > 0.5 { reframe = nil }
                if !isOverview { memory?.keep(camera, tripID: initializedTripID, dayID: initializedDayID) }
            }
        }
        if deferProjection {
            pendingRegion = region
        } else {
            pendingRegion = nil
            latestRegion = region
            let requested = requestedMove.map { Date().timeIntervalSince($0) < 2 } ?? false
            requestedMove = nil
            publishedFit = nil
            settleProjection(atOnce: requested)
        }
    }

    func recordViewportSize(_ size: CGSize, deferProjection: Bool) {
        let resized = size != (pendingViewportSize ?? viewportSize)
        if deferProjection {
            pendingViewportSize = size
        } else {
            pendingViewportSize = nil
            if viewportSize != size {
                viewportSize = size
                // The same region at another size is another scale.
                if latestRegion != nil { settleProjection(atOnce: false) }
            }
        }
        guard resized else { return }
        if reframe == nil, framedScope, let framed = framedRequest {
            // Still framed on the whole trip or day, as first framed before the map had its size (a wide
            // trip's camera is worked out from the size): framed again for the size it has now.
            fitScope(framed.coordinates, margin: framed.margin)
        } else {
            reframeForNewSize()
        }
    }

    func publishPendingViewport() {
        let resized = pendingViewportSize.map { $0 != viewportSize } ?? false
        if let size = pendingViewportSize, resized { viewportSize = size }
        if let region = pendingRegion { publishRegion(region) }
        else if resized, let latestRegion { publishRegion(latestRegion) }
        pendingViewportSize = nil
        pendingRegion = nil
    }

    /// The projection a region stands for at the current viewport size, keeping the steps now shown.
    func projection(for region: MKCoordinateRegion) -> RecallMapProjection? {
        RecallMapProjection.make(latitude: region.center.latitude, longitude: region.center.longitude,
            latitudeSpan: region.span.latitudeDelta, longitudeSpan: region.span.longitudeDelta,
            width: viewportSize.width, height: viewportSize.height, previous: projection)
    }

    /// A region the app itself chose (a fit): shown at once.
    private func publishRegion(_ region: MKCoordinateRegion) {
        settle?.cancel(); settle = nil
        latestRegion = region
        guard let next = projection(for: region) else { return }
        if settlingProjection != nil { settlingProjection = nil }
        if projection != next { projection = next }
    }

    private func turn(to degrees: Double) {
        guard degrees.isFinite else { return }
        let whole = degrees.rounded().truncatingRemainder(dividingBy: 360)
        let next = whole < 0 ? whole + 360 : whole
        if heading != next { heading = next }
    }

    /// A camera MapKit reported. A gesture reports one at every pause; only the last counts, once no
    /// other has followed for a moment. It is then offered as `settlingProjection`, or dropped when
    /// it stands for the projection already shown.
    private func settleProjection(atOnce: Bool) {
        settle?.cancel(); settle = nil
        if atOnce { offerProjection(); return }
        settle = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            // A newer camera can cancel this one after the sleep has ended but before it gets here.
            guard !Task.isCancelled else { return }
            self?.settle = nil
            self?.offerProjection()
        }
    }

    private func offerProjection() {
        guard let latestRegion, let next = projection(for: latestRegion) else { return }
        if next == projection {
            if settlingProjection != nil { settlingProjection = nil }
        } else if settlingProjection != next {
            settlingProjection = next
        }
    }

    /// Whether the projection shown is the region MapKit will report for the app's own fit of a
    /// rectangle, which MapKit has yet to report: its marks are laid out at once, since the report
    /// will not move them. Not after any other move (a framed area, a camera across half the globe, a
    /// zoom step, a restored or recentred camera), whose region is an estimate until MapKit reports it.
    var showsOwnFit: Bool { publishedFit.map { Date().timeIntervalSince($0) < 2 } ?? false }

    /// The marks for a camera are ready and about to be drawn. When that camera is the one waiting,
    /// it becomes the projection shown, in the same update as its marks. False when a newer camera
    /// has settled since: its own marks are on their way, and these are dropped.
    @discardableResult func show(_ settled: RecallMapProjection?) -> Bool {
        guard let waiting = settlingProjection else { return true }
        guard waiting == settled else { return false }
        settlingProjection = nil
        if projection != waiting { projection = waiting }
        return true
    }

    /// Whether the camera was asked to move.
    @discardableResult func fit(_ all: [GeoCoordinate], force: Bool = false, margin: Double = RecallMapStyle.fitMargin, animated: Bool = false) -> Bool {
        // A position of exactly 0°, 0° is a missing fix, whichever record carried it.
        let located = all.filter { !$0.isNullIsland }
        let coordinates = located.isEmpty ? all : located
        if !coordinates.isEmpty { awaitsFirstFit = false }
        let fitted = RecallMapStyle.fittedCamera(coordinates, viewport: pendingViewportSize ?? viewportSize, margin: margin)
        // MapKit can coalesce an identical fit without sending a new onEnd event.
        // Do not discard its last reported pose when the requested bounds stay the same.
        if !force, !camera.positionedByUser, let rect = fitted.rect, let prior = camera.rect,
           rect.origin.x == prior.origin.x, rect.origin.y == prior.origin.y,
           rect.size.width == prior.size.width, rect.size.height == prior.size.height { return false }
        // The region MapKit will show: the fitted rectangle at the map's proportions. Published as it is,
        // MapKit's own report of the camera matches it, and the marks are not laid out a second time.
        let target = fitted.rect.map { MKCoordinateRegion($0) } ?? RecallMapStyle.region(coordinates)
        // The lines are cut for the destination at once (`publishRegion`): an ease starting outside
        // the destination's line window would show the old view without its lines, so it jumps.
        if animated, isNear(target.center, span: target.span.latitudeDelta * 111_320), shownWithin(projection(for: target)) {
            withAnimation(.easeInOut(duration: 0.35)) { camera = fitted }
        } else { camera = fitted }
        framedScope = false; framedPose = nil; reframe = nil; keptArea = nil
        pendingRegion = nil
        requestedMove = Date()
        // A rectangle MapKit shows as published; a camera (wider than half the globe, or across the
        // antimeridian) MapKit frames by its own field of view, which the region only estimates.
        publishedFit = fitted.rect == nil ? nil : requestedMove
        publishRegion(target)
        viewportCamera = nil
        turn(to: 0)
        if canZoom { canZoom = false }
        return true
    }
    /// Two reports of one camera: MapKit settling again on the same framing.
    private static func samePose(_ a: MapCamera, _ b: MapCamera) -> Bool {
        let offset = MKMapPoint(a.centerCoordinate).distance(to: MKMapPoint(b.centerCoordinate))
        let turned = abs((a.heading - b.heading + 540).truncatingRemainder(dividingBy: 360) - 180)
        return abs(a.distance - b.distance) <= a.distance * 0.01 && offset <= a.distance * 0.01
            && turned < 1 && abs(a.pitch - b.pitch) < 1
    }
    func fitArea(around point: GeoCoordinate, radius: Double) {
        guard radius.isFinite, radius > 0 else { return }
        let center = CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
        let region = MKCoordinateRegion(center: center, latitudinalMeters: radius * 2.6, longitudinalMeters: radius * 2.6)
        camera = .region(region); framedScope = false; framedPose = nil; reframe = nil; keptArea = nil; pendingRegion = nil; requestedMove = Date(); publishedFit = nil
        publishRegion(region); viewportCamera = nil; canZoom = false
        turn(to: 0)
    }
    func retainCamera() { if let viewportCamera { camera = .camera(viewportCamera) } }

    /// The view shown before the itinerary moved this map to look at something up close (the whole trip
    /// framed, else the area shown), and the day that look belongs to (`hold`, `releaseHold`).
    @ObservationIgnored private var held: (framed: (coordinates: [GeoCoordinate], margin: Double)?, area: MKMapRect?, dayID: String)?
    /// The day of the look this map is held on, if any.
    var heldDayID: String? { held?.dayID }
    /// The map is about to look at something of `dayID` up close: it keeps the view it shows to go back
    /// to. Over several looks the first view is kept, and the latest look's day.
    func hold(dayID: String) {
        if held != nil { held?.dayID = dayID; return }
        held = (framedScope ? framedRequest : nil, (pendingRegion ?? latestRegion).map(RecallMapStyle.mapRect), dayID)
    }
    /// Back to the view kept by `hold`: the whole trip framed again (at the map's size now), or the same
    /// area; without either, the map asks its view to frame its scope.
    func releaseHold() {
        guard let back = held else { return }
        held = nil
        if let framed = back.framed { fitScope(framed.coordinates, margin: framed.margin) }
        else if let area = back.area { show(area) }
        else { requestFit() }
    }

    /// The camera a photo group was opened up close from (`expand`), to go back to.
    @ObservationIgnored private(set) var expandedFrom: MapCamera?
    /// Opens a photo group up close: at least one zoom step in from the camera shown (`stepIn`), close
    /// enough to frame `coordinates` with room around them for the photos fanned out, never closer than
    /// `closest` metres across. The camera shown before is kept for `closeExpansion`. Another group
    /// opened while one is open is framed without the step in, so the map does not keep zooming.
    func expand(onto coordinates: [GeoCoordinate], closest: Double = 320, stepIn: Bool = true) {
        let located = coordinates.filter { !$0.isNullIsland }
        guard let first = located.first else { return }
        if expandedFrom == nil { expandedFrom = viewportCamera }
        let size = pendingViewportSize ?? viewportSize
        let fitted = RecallMapStyle.fittedRect(located, viewport: size, margin: 1.8)
        let least = closest * MKMapPointsPerMeterAtLatitude(first.latitude)
        let aspect = size.height > 0 ? max(0.05, min(20, size.width / size.height)) : 2
        var width = max(least, fitted.width, fitted.height * aspect)
        if stepIn, let shown = (pendingRegion ?? latestRegion).map(RecallMapStyle.mapRect) {
            // One step in at least, and never out.
            width = min(shown.width, max(least, min(width, shown.width / 2)))
        }
        let height = width / aspect
        show(MKMapRect(x: fitted.midX - width / 2, y: fitted.midY - height / 2, width: width, height: height))
    }
    /// Back to the camera shown before the group was opened, if it is still known.
    func closeExpansion() {
        guard let previous = expandedFrom else { return }
        expandedFrom = nil
        camera = .camera(previous)
        viewportCamera = previous
        framedScope = false; framedPose = nil; reframe = nil; keptArea = nil
        requestedMove = Date()
    }
    /// Forgets the camera to go back to: the map moved on (another day, another trip).
    func dropExpansion() { expandedFrom = nil }

    /// The map is about to take another size (another map arrangement): it keeps showing the same
    /// area, not the same zoom, which a taller map would show closer. A map framed on the whole trip or
    /// day is framed again for its new size. Done again when the new size arrives within `window` seconds.
    func keepVisibleArea(for window: TimeInterval = 1.5) {
        let until = Date().addingTimeInterval(window)
        if framedScope, let framed = framedRequest {
            fitScope(framed.coordinates, margin: framed.margin)
            reframe = (.scope(framed.coordinates, margin: framed.margin), until)
            reframedAt = Date()
            return
        }
        // Hidden since it was last kept: the camera it would settle on was never reported.
        if viewportCamera == nil, let keptArea {
            show(keptArea)
            reframe = (.area(keptArea), until)
            return
        }
        guard let pose = viewportCamera, let region = pendingRegion ?? latestRegion else { return }
        // A turned or tilted map keeps its camera: a rectangle on the flat map cannot say how it was turned.
        let turned = abs((pose.heading + 540).truncatingRemainder(dividingBy: 360) - 180)
        guard turned < 1, abs(pose.pitch) < 1 else { retainCamera(); return }
        let area = RecallMapStyle.mapRect(region)
        show(area)
        reframe = (.area(area), until)
    }

    private func show(_ area: MKMapRect) {
        camera = RecallMapStyle.position(showing: area, viewport: pendingViewportSize ?? viewportSize)
        framedScope = false; framedPose = nil
        keptArea = area
        requestedMove = Date(); reframedAt = requestedMove; publishedFit = nil
        // The camera the map settles on is not known until MapKit reports it.
        viewportCamera = nil
        if canZoom { canZoom = false }
    }

    private func reframeForNewSize() {
        guard let pending = reframe else { return }
        guard pending.until > Date() else { reframe = nil; return }
        switch pending.kind {
        case .area(let area): show(area)
        case .scope(let coordinates, let margin): fitScope(coordinates, margin: margin); reframedAt = Date()
        }
        reframe = pending
    }
    @discardableResult func zoom(inward: Bool) -> Bool {
        guard var pose = viewportCamera else { return false }
        let factor = inward ? 0.8 : 1 / 0.8
        let next = min(60_000_000, max(25, pose.distance * factor))
        guard next != pose.distance else { return false }
        pose.distance = next
        camera = .camera(pose)
        viewportCamera = pose
        framedScope = false; framedPose = nil; reframe = nil; keptArea = nil
        requestedMove = Date(); publishedFit = nil
        return true
    }
    func requestFit() { fitRequest &+= 1 }

    func focus(coordinate: GeoCoordinate) {
        // Until MapKit reports the fitted viewport, retain that fit rather than
        // inventing a single-photo zoom level during the navigation transition.
        guard var retained = viewportCamera else { return }
        retained.centerCoordinate = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
        camera = .camera(retained)
        viewportCamera = retained
        framedScope = false; framedPose = nil; reframe = nil; keptArea = nil
        requestedMove = Date(); publishedFit = nil
    }

    /// The points a map line is drawn with. `tolerance` (metres) simplifies the line for a whole-trip
    /// map; zero draws every point. Each tolerance keeps its own points, so zooming between steps goes
    /// back to the ones already made.
    ///
    /// A map line goes to SwiftUI's `Map` as its points, never as an `MKPolyline`: the map keeps the
    /// overlay of a line whose points equal the last ones, but takes an `MKPolyline` (even the same
    /// object) away and adds it again each time it evaluates that content, and MapKit pays for every
    /// overlay it adds or removes.
    func mapLine(key: String, geometry: [GeoCoordinate], generation: UInt64, tolerance: Double = 0) -> [CLLocationCoordinate2D] {
        prepare(generation)
        let slot = tolerance > 0 ? "\(key)@\(tolerance)" : key
        // Within a generation a redraw checks only the line's size and a few of its points; a line
        // that grows as directions arrive changes its size. Its whole content is hashed only when
        // it is first asked for in a new generation or has visibly changed.
        let fingerprint = Self.fingerprint(geometry)
        if let retained = polylines[slot], retained.fingerprint == fingerprint { return shown(retained, key: key, tolerance: tolerance) }
        let signature = Self.signature(geometry)
        if let retained = polylines[slot] ?? retiredPolylines[slot], retained.signature == signature {
            polylines[slot] = retained
            return shown(retained, key: key, tolerance: tolerance)
        }
        let drawn = tolerance > 0 ? RecallLineSimplifier.simplify(geometry, tolerance: tolerance) : geometry
        // A line that simplifies to the same points at the new zoom hands over the same points, so the
        // map keeps its overlay.
        let shape = Self.signature(drawn)
        let line: [CLLocationCoordinate2D]
        if let shown = shownShapes[key], shown.shape == shape { line = shown.line } else { line = Self.mapLine(drawn) }
        shownShapes[key] = (shape, line)
        let retained = RetainedLine(fingerprint: fingerprint, signature: signature, shape: shape, line: line)
        polylines[slot] = retained
        return retained.line
    }

    /// `mapLine(key:geometry:generation:tolerance:)` of every line, in their order, with the same
    /// points and the same lines kept: the kept lines are looked up here, one at a time; the content of
    /// the lines not kept is hashed, and then the lines still to draw simplified, side by side; what
    /// is made is kept here, in the lines' order. Lines that share a key, and fewer than `minimum`
    /// lines to work on, go one at a time.
    func mapLines(_ lines: [(key: String, geometry: [GeoCoordinate])], generation: UInt64, tolerance: Double = 0,
                  width: Int = RoutingTuning.workers, minimum: Int = 8) -> [[CLLocationCoordinate2D]] {
        prepare(generation)
        func slot(_ key: String) -> String { tolerance > 0 ? "\(key)@\(tolerance)" : key }
        // The kept lines before the first that is not, one at a time as before: on a redraw, all of them.
        var kept: [[CLLocationCoordinate2D]] = []
        for line in lines {
            guard let retained = polylines[slot(line.key)], retained.fingerprint == Self.fingerprint(line.geometry) else { break }
            kept.append(shown(retained, key: line.key, tolerance: tolerance))
        }
        guard kept.count < lines.count else { return kept }
        let rest = Array(lines[kept.count...])
        guard rest.count > 1, Set(rest.map(\.key)).count == rest.count else {
            return kept + rest.map { mapLine(key: $0.key, geometry: $0.geometry, generation: generation, tolerance: tolerance) }
        }
        func side(_ count: Int) -> Int { count < minimum ? 1 : width }
        var drawn = [[CLLocationCoordinate2D]?](repeating: nil, count: rest.count)
        var fingerprints = [Int](repeating: 0, count: rest.count)
        var unkept: [Int] = []
        for (index, line) in rest.enumerated() {
            fingerprints[index] = Self.fingerprint(line.geometry)
            if let retained = polylines[slot(line.key)], retained.fingerprint == fingerprints[index] {
                drawn[index] = shown(retained, key: line.key, tolerance: tolerance)
            } else { unkept.append(index) }
        }
        let signatures = ParallelWork.mapInOrder(unkept, width: side(unkept.count)) { Self.signature(rest[$0].geometry) }
        var made: [(index: Int, signature: Int)] = []
        for (index, signature) in zip(unkept, signatures) {
            let key = rest[index].key
            if let retained = polylines[slot(key)] ?? retiredPolylines[slot(key)], retained.signature == signature {
                polylines[slot(key)] = retained
                drawn[index] = shown(retained, key: key, tolerance: tolerance)
            } else { made.append((index, signature)) }
        }
        let shapes = ParallelWork.mapInOrder(made, width: side(made.count)) { item -> (shape: Int, line: [CLLocationCoordinate2D]) in
            let geometry = rest[item.index].geometry
            let simplified = tolerance > 0 ? RecallLineSimplifier.simplify(geometry, tolerance: tolerance) : geometry
            return (Self.signature(simplified), Self.mapLine(simplified))
        }
        for (item, shape) in zip(made, shapes) {
            let key = rest[item.index].key
            // A line that simplifies to the same points as the shown ones hands over those points.
            let line: [CLLocationCoordinate2D]
            if let shown = shownShapes[key], shown.shape == shape.shape { line = shown.line } else { line = shape.line }
            shownShapes[key] = (shape.shape, line)
            polylines[slot(key)] = RetainedLine(fingerprint: fingerprints[item.index], signature: item.signature, shape: shape.shape, line: line)
            drawn[item.index] = line
        }
        return kept + drawn.map { $0! }
    }

    /// Points made earlier are drawn again. On the whole-trip map, where each zoom step has its own,
    /// they are noted as the line's shown shape, so the next step is compared with what is on screen.
    private func shown(_ retained: RetainedLine, key: String, tolerance: Double) -> [CLLocationCoordinate2D] {
        if tolerance > 0, shownShapes[key]?.shape != retained.shape { shownShapes[key] = (retained.shape, retained.line) }
        return retained.line
    }

    /// The parts of a drawn line to hand MapKit (`RecallLineClipper`): the whole line while it lies
    /// within the shown projection's line window, else only its runs that reach it. The parts are kept
    /// for the window they were cut for, so a redraw, or a pan within the projection, hands MapKit the
    /// same arrays and it keeps the overlays. Only drawing is cut: hit testing, photo placement and
    /// the marks along lines read the whole geometry.
    func clippedLine(id: String, points: [CLLocationCoordinate2D]) -> [[CLLocationCoordinate2D]] {
        let window = projection?.lineWindow
        if let kept = clippedLines[id] ?? retiredClippedLines[id], kept.window == window, RecallMapLineContent.same(kept.points, points) {
            clippedLines[id] = kept
            return kept.parts
        }
        let parts = Self.clipped(points, window: window)
        clippedLines[id] = ClippedLine(points: points, window: window, parts: parts)
        return parts
    }

    /// `clippedLine(id:points:)` of every line, in their order, with the same parts kept: the kept
    /// parts are looked up here, one at a time; the lines not kept for the shown window are cut side
    /// by side, and what is cut is kept here, in the lines' order. Lines that share an id, and fewer
    /// than `minimum` lines to cut, go one at a time.
    func clippedLines(_ lines: [(id: String, points: [CLLocationCoordinate2D])], width: Int = RoutingTuning.workers,
                      minimum: Int = 8) -> [[[CLLocationCoordinate2D]]] {
        let window = projection?.lineWindow
        // The kept parts before the first line that is not, one at a time as before: on a redraw, all of them.
        var kept: [[[CLLocationCoordinate2D]]] = []
        for line in lines {
            guard let retained = clippedLines[line.id] ?? retiredClippedLines[line.id], retained.window == window,
                  RecallMapLineContent.same(retained.points, line.points) else { break }
            clippedLines[line.id] = retained
            kept.append(retained.parts)
        }
        guard kept.count < lines.count else { return kept }
        let rest = Array(lines[kept.count...])
        guard rest.count > 1, Set(rest.map(\.id)).count == rest.count else { return kept + rest.map { clippedLine(id: $0.id, points: $0.points) } }
        var parts = [[[CLLocationCoordinate2D]]?](repeating: nil, count: rest.count)
        var cutting: [Int] = []
        for (index, line) in rest.enumerated() {
            if let retained = clippedLines[line.id] ?? retiredClippedLines[line.id], retained.window == window, RecallMapLineContent.same(retained.points, line.points) {
                clippedLines[line.id] = retained
                parts[index] = retained.parts
            } else { cutting.append(index) }
        }
        let cut = ParallelWork.mapInOrder(cutting, width: cutting.count < minimum ? 1 : width) { Self.clipped(rest[$0].points, window: window) }
        for (index, made) in zip(cutting, cut) {
            clippedLines[rest[index].id] = ClippedLine(points: rest[index].points, window: window, parts: made)
            parts[index] = made
        }
        return kept + parts.map { $0! }
    }

    /// `points` cut to `window`: the same array when nothing is cut.
    nonisolated static func clipped(_ points: [CLLocationCoordinate2D], window: RecallMapWindow?) -> [[CLLocationCoordinate2D]] {
        guard let window, let ranges = RecallLineClipper.ranges(count: points.count, window: window, point: { (points[$0].latitude, points[$0].longitude) })
        else { return [points] }
        return ranges.map { Array(points[$0]) }
    }

    /// The whole-trip simplification tolerance: from the trip's extent (kept while the extent holds),
    /// refined to about a screen point at the shown zoom, in the projection's steps of sixteen.
    func overviewTolerance(_ coordinates: [GeoCoordinate], key: String) -> Double {
        let signature = coordinates.count
        let trip: Double
        if let retained = simplifiedSets[key], retained.signature == signature { trip = retained.tolerance } else {
            trip = RecallLineSimplifier.overviewTolerance(coordinates)
            simplifiedSets = [key: (signature, trip)]
        }
        return RecallLineSimplifier.zoomedTolerance(trip: trip, step: projection?.step)
    }

    /// One number for what the photo estimates are made from: every photo's time, position and how
    /// it was placed, the trip revision, and how many photos have recorded readings.
    nonisolated static func photoSignature(_ photos: [TripPhotoMoment], revision: UUID, recorded: Int) -> Int {
        var hasher = Hasher()
        hasher.combine(revision); hasher.combine(recorded); hasher.combine(photos.count)
        for photo in photos {
            hasher.combine(photo.photoID); hasher.combine(photo.time)
            hasher.combine(photo.coordinate?.latitude); hasher.combine(photo.coordinate?.longitude)
            hasher.combine(photo.locationBasis.rawValue)
            hasher.combine(photo.clockRevisionID); hasher.combine(photo.locationRevisionID)
            hasher.combine(photo.manualAnchor?.coordinate?.latitude); hasher.combine(photo.manualAnchor?.coordinate?.longitude)
            hasher.combine(photo.manualAnchor?.radiusMeters); hasher.combine(photo.manualAnchor?.placeName)
        }
        return hasher.finalize()
    }

    /// A cheap identity of a line: its size and its first, middle and last points.
    static func fingerprint(_ geometry: [GeoCoordinate]) -> Int {
        var hasher = Hasher()
        hasher.combine(geometry.count)
        for point in [geometry.first, geometry.isEmpty ? nil : geometry[geometry.count / 2], geometry.last] {
            hasher.combine(point?.latitude); hasher.combine(point?.longitude)
        }
        return hasher.finalize()
    }

    nonisolated private static func signature(_ geometry: [GeoCoordinate]) -> Int {
        var hasher = Hasher()
        hasher.combine(geometry.count)
        for point in geometry { hasher.combine(point.latitude); hasher.combine(point.longitude) }
        return hasher.finalize()
    }

    func coordinates(key: String, generation: UInt64, build: () -> [GeoCoordinate]) -> [GeoCoordinate] {
        prepare(generation)
        if let retained = coordinateSets.value(key) { return retained }
        let retained = build()
        coordinateSets.insert(retained, for: key)
        return retained
    }

    /// The links between photos, by a key that names the drawn routes they were made against
    /// (`RecallMapKeys.connectors`): a day map's links are made against that day's routes and are never
    /// shared with another day's. They are made away from the main actor, so the first look at a day
    /// never waits on the whole trip's links: until they land, the links this map (`family`) drew last
    /// stand in, with their own key, or none on a map that drew none yet. `make` runs on the main actor
    /// only when the links must be made, and gathers what the returned work needs.
    func connectors(key: String, family: String, generation: UInt64,
                    make: () -> @Sendable () -> [RecallConnector]) -> (key: String, lines: [RecallConnector])? {
        _ = connectorRevision
        prepare(generation)
        if let ready = connectorSets.value(key) {
            latestConnectors[family] = (key, ready)
            return (key, ready)
        }
        startConnectors(key: key, generation: generation, awaited: true, make: make)
        // Under a key of their own: what is derived from them is never taken for the links that land.
        return latestConnectors[family].map { ("stale:" + $0.key, $0.lines) }
    }

    /// Makes the links for `key` ahead (a neighbouring day), at a low priority, unless they are kept,
    /// already being made, or the map is busy with as many as it makes at once.
    func prefetchConnectors(key: String, generation: UInt64, make: () -> @Sendable () -> [RecallConnector]) {
        prepare(generation)
        guard !connectorSets.contains(key), connectorWork[key] == nil, connectorWork.count < Self.connectorWorkLimit else { return }
        startConnectors(key: key, generation: generation, awaited: false, make: make)
    }

    /// Whether links a map waits to draw are still being made.
    var awaitsConnectors: Bool { connectorWork.values.contains { $0.awaited } }

    /// Returns once every link set being made has landed (or was let go).
    func connectorsLanded() async {
        while let work = connectorWork.values.first?.task { await work.value }
    }

    /// The day shown and its two neighbours.
    private static let connectorWorkLimit = 3

    private func startConnectors(key: String, generation: UInt64, awaited: Bool, make: () -> @Sendable () -> [RecallConnector]) {
        if let running = connectorWork[key] {
            if awaited, !running.awaited { connectorWork[key] = (running.task, true) }
            return
        }
        // Only the latest days asked for are made; older asks made ahead are let go. Links a map is
        // waiting to draw are never let go: nothing would ask for them again, and that map would keep
        // the links it drew last (a whole flight was left out of a day this way).
        if connectorWork.count >= Self.connectorWorkLimit {
            for (ahead, work) in connectorWork where !work.awaited {
                work.task.cancel()
                connectorWork.removeValue(forKey: ahead)
            }
        }
        let build = make()
        let task = Task { [weak self] in
            let worker = Task.detached(priority: awaited ? .userInitiated : .utility) { () -> ([RecallConnector], Duration) in
                let start = ContinuousClock.now
                let lines = build()
                return (lines, .now - start)
            }
            let (lines, took) = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled else { return }
            let waited = self.connectorWork.removeValue(forKey: key)?.awaited ?? awaited
            // A day switch counts the links it waited for (`RecallDaySwitchTrace`).
            if waited { RecallDaySwitchTrace.shared.add("links build", took) }
            // Links made for data since replaced are not kept (a new generation let go of this work).
            guard self.projectedGeneration == generation else { return }
            self.connectorSets.insert(lines, for: key)
            if waited { self.connectorRevision &+= 1 }
        }
        connectorWork[key] = (task, awaited)
    }

    /// The photo estimates and what they are made from, kept apart from `cached` so that a busy map
    /// (playback, zoom, new directions) never empties them and runs the GPS fusion again: the
    /// placements, the estimates from the recorded positions and those that follow the drawn roads.
    /// Kept across map generations: `key` must name everything the value is made from.
    func estimates<Value>(key: String, generation: UInt64, build: () -> Value) -> Value {
        prepare(generation)
        if let retained = estimateSets.value(key) as? Value { return retained }
        let retained = build()
        estimateSets.insert(retained, for: key)
        return retained
    }

    /// Any other value derived from the trip's data, kept until that data changes. A camera move
    /// reuses it, so panning does no per-photo work beyond clustering.
    func cached<Value>(_ key: String, generation: UInt64, build: () -> Value) -> Value {
        prepare(generation)
        if let retained = valueSets.value(key) as? Value { return retained }
        let value = build()
        valueSets.insert(value, for: key)
        return value
    }

    /// The lanes for one set of lines at one zoom step, and in `window` when there is one
    /// (`RecallLaneLayout`), and the key they were laid out for. Each is laid out once, off the main actor, so a zoom step never waits on it; until it
    /// is ready the lanes of the same lines at the step shown before stand in (a little wide or narrow
    /// for a moment), or none for lines just changed. `lines` is the lines' identity: their ids, times
    /// and every point.
    func lanes(_ input: [RecallLaneLayout.Line], lines: Int, unit: Double, window: RecallMapWindow?) -> (key: Int, lanes: [String: [GeoCoordinate]])? {
        _ = laneRevision
        var hasher = Hasher()
        hasher.combine(lines); hasher.combine(unit)
        if let window { hasher.combine(window.latitude); hasher.combine(window.longitude); hasher.combine(window.latitudeSpan); hasher.combine(window.longitudeSpan) }
        let key = hasher.finalize()
        if let ready = laneSets[key] { return (key, ready.lanes) }
        if laneWork[key] == nil {
            // Only the latest asks are laid out; older ones are let go.
            if laneWork.count >= 2 {
                for work in laneWork.values { work.cancel() }
                laneWork.removeAll()
            }
            laneWork[key] = Task { [weak self] in
                let worker = Task.detached(priority: .userInitiated) { () -> ([String: [GeoCoordinate]], Duration) in
                    let start = ContinuousClock.now
                    let laid = RecallLaneLayout.lanes(input, unit: unit, window: window)
                    return (laid, .now - start)
                }
                let (laid, took) = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
                guard let self, !Task.isCancelled else { return }
                RecallDaySwitchTrace.shared.add("lanes layout", took)
                self.laneWork[key] = nil
                if self.laneSets.count >= 6 { self.laneSets.removeAll(keepingCapacity: true) }
                self.laneSets[key] = (lines, laid)
                self.latestLanes = (lines, key)
                self.laneRevision &+= 1
            }
        }
        if let latest = latestLanes, latest.lines == lines, let stale = laneSets[latest.key] { return (latest.key, stale.lanes) }
        return nil
    }

    /// Whether lanes asked for are still being laid out: lines drawn now stand in for them.
    var lanesPending: Bool { !laneWork.isEmpty }

    /// The identity of lines to lay out in lanes: their ids, times and every point, worked out once per
    /// map generation for lines whose ids and sampled points (`fingerprint`) are the same.
    func laneLines(_ lines: [RecallLaneLayout.Line], generation: UInt64) -> Int {
        var quick = Hasher()
        for line in lines { quick.combine(line.id); quick.combine(line.start); quick.combine(line.end); quick.combine(Self.fingerprint(line.geometry)) }
        return cached("lane-lines:\(quick.finalize())", generation: generation) { () -> Int in
            var hasher = Hasher()
            for line in lines {
                hasher.combine(line.id); hasher.combine(line.start); hasher.combine(line.end); hasher.combine(Self.signature(line.geometry))
            }
            return hasher.finalize()
        }
    }

    /// `window` when the lines reach beyond it (then only what is near it is laid out, which at a street's
    /// zoom is all that can be), and nil when they all lie inside it or the window is as wide as the
    /// world, so that the layout, and the key it is kept by, do not change with the window at the zooms
    /// where it would clip nothing.
    func laneWindow(_ lines: [RecallLaneLayout.Line], identity: Int, window: RecallMapWindow, generation: UInt64) -> RecallMapWindow? {
        guard RecallLaneLayout.clips(window) else { return nil }
        let bounds = cached("lane-bounds:\(identity)", generation: generation) { () -> [GeoCoordinate] in
            var south = Double.infinity, north = -Double.infinity, west = Double.infinity, east = -Double.infinity
            for line in lines { for point in line.geometry {
                south = min(south, point.latitude); north = max(north, point.latitude); west = min(west, point.longitude); east = max(east, point.longitude)
            } }
            guard south <= north, west <= east else { return [] }
            return [south, north].flatMap { latitude in [west, east].compactMap { try? GeoCoordinate(latitude: latitude, longitude: $0) } }
        }
        return bounds.count == 4 && bounds.allSatisfy(window.contains) ? nil : window
    }

    /// Back to a camera the owner had, after a short look somewhere else.
    func restore(_ pose: MapCamera, animated: Bool = false) {
        if animated { withAnimation(.easeInOut(duration: 0.35)) { camera = .camera(pose) } } else { camera = .camera(pose) }
        viewportCamera = pose
        framedScope = false; framedPose = nil; reframe = nil; keptArea = nil
        turn(to: pose.heading)
        pendingRegion = nil
        requestedMove = Date(); publishedFit = nil
    }

    /// A line's points as a map line takes them (see `mapLine(key:geometry:generation:tolerance:)`).
    nonisolated static func mapLine(_ geometry: [GeoCoordinate]) -> [CLLocationCoordinate2D] {
        geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }

    private func prepare(_ generation: UInt64) {
        guard projectedGeneration != generation else { return }
        projectedGeneration = generation
        // Lines not drawn again during the next generation are released.
        retiredPolylines = polylines
        // Shapes of lines no longer drawn are let go with them.
        let kept = Set(polylines.keys.map { $0.split(separator: "@", maxSplits: 1).first.map(String.init) ?? $0 })
        shownShapes = shownShapes.filter { kept.contains($0.key) }
        polylines.removeAll(keepingCapacity: true)
        retiredClippedLines = clippedLines
        clippedLines.removeAll(keepingCapacity: true)
        coordinateSets.removeAll()
        connectorSets.removeAll()
        // Links being made for the old data are let go; the links drawn last stay until new ones land.
        for work in connectorWork.values { work.task.cancel() }
        connectorWork.removeAll()
        valueSets.removeAll()
        // The estimates stay: their keys name what they are made from.
    }
}

/// Work made once, by whoever needs it first, wherever that is: a caller that comes while it runs waits
/// for its result. The trip's link points are kept this way, so the neighbouring days' links, made
/// at the same time away from the main actor, share one pass over the trip's photos. The work is let
/// go once it has run, so the photos, fixes and track it was made from are not kept with its result.
final class RecallSharedWork<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var made: Value?
    private var work: (@Sendable () -> Value)?
    init(_ work: @escaping @Sendable () -> Value) { self.work = work }
    func result() -> Value {
        lock.lock(); defer { lock.unlock() }
        if let made { return made }
        guard let work else { preconditionFailure("shared work lost before it ran") }
        let value = work()
        made = value
        self.work = nil
        return value
    }
}

extension RecallSharedWork where Value == [RecallConnectorBuilder.Point] {
    /// The trip's link points (`RecallTripPoints.make`: the GPS fusion over every photo), made when a
    /// day's links first read `result()` and never when this is built, which the main actor does.
    /// `make` is `RecallTripPoints.make`; a test passes its own to see where and how often it runs.
    static func tripPoints(photos: [RecallTripPoints.Photo], fixes: [PhotoFixFusion.Fix], stops: [RecallConnectorBuilder.Point],
        track: [RecallConnectorBuilder.TrackSample],
        make: @escaping @Sendable ([RecallTripPoints.Photo], [PhotoFixFusion.Fix], [RecallConnectorBuilder.Point], [RecallConnectorBuilder.TrackSample])
            -> [RecallConnectorBuilder.Point] = { RecallTripPoints.make(photos: $0, fixes: $1, stops: $2, track: $3) }) -> Self {
        Self { make(photos, fixes, stops, track) }
    }
}

/// The work that makes one day map's links. It is the only thing handed to the map's worker, and it
/// reads the trip's shared points inside itself: nothing of the whole-trip fusion runs where it is built.
enum RecallDayLinks {
    static func work(points: RecallSharedWork<[RecallConnectorBuilder.Point]>, flights: [DateInterval], unconfirmed: [DateInterval],
        ground: [DateInterval] = [], covers: [RecallConnectorBuilder.Cover], infersFlights: Bool, grounded: [DateInterval], airports: FlightAirports?,
        days: [TripRecallDay], photoTimes: [Date], tickets: [FlightTicketLeg] = []) -> @Sendable () -> [RecallConnector] {
        return {
            let lines = RecallConnectorBuilder.connectors(points: points.result(), flights: flights, unconfirmed: unconfirmed, ground: ground, covers: covers,
                infersFlights: infersFlights, grounded: grounded, airports: airports, tickets: tickets)
            return RecallConnectorBuilder.dayPieces(lines, days: days, photoTimes: photoTimes, flights: flights)
        }
    }
}
