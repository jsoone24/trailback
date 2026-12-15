import CoreGraphics
import Foundation
import Observation
import JourneyCore

/// What the day map is being edited for: nothing, a route being drawn by hand (`RecallOwnerRouteDraft`),
/// or 옮기기 상태, where photos' pins wobble and are moved by dragging them.
enum RecallMapEditMode {
    case none
    case drawingRoute(RecallOwnerRouteDraft)
    case placing(RecallMapPlacing.Scope)

    /// Clicks on the map's photos and places belong to the edit, not to their own previews and lists.
    var isActive: Bool { if case .none = self { false } else { true } }
    var isDrawingRoute: Bool { if case .drawingRoute = self { true } else { false } }
    var placingScope: RecallMapPlacing.Scope? { if case .placing(let scope) = self { scope } else { nil } }
}

/// 옮기기 상태 on the day map: which photos can be moved, where a photo without a place first stands,
/// the move under way from the keyboard, and how many photos were moved. Every finished move is
/// written at once as one undo step (`ArchiveStore.movePhotosOnMap`); leaving never discards anything.
@MainActor @Observable
final class RecallMapPlacing {
    enum Scope: Equatable {
        /// 사진 위치 옮기기: every photo the day map shows, by its icon (a bundle moves as a whole).
        case all
        /// 지도에서 위치 옮기기: the chosen photos, each on a pin of its own.
        case photos(Set<UUID>)

        func contains(_ id: UUID) -> Bool {
            switch self {
            case .all: true
            case .photos(let ids): ids.contains(id)
            }
        }
    }

    private(set) var scope: Scope?
    var isActive: Bool { scope != nil }
    /// The trip day (`TripRecallDay.id`) the mode opened on.
    private(set) var dayKey: String?
    /// A new mode opened: the workspace brings its day and the day map into view, and the map frames it.
    private(set) var startToken: UUID?
    /// Where the map frames the photos when the mode opens (`ArchiveStore.placeEditStart`).
    private(set) var frame: [GeoCoordinate] = []
    /// Where a chosen photo the map cannot place yet first stands, as a "?" pin.
    private(set) var starts: [UUID: GeoCoordinate] = [:]
    /// Where photos were just put, until the library has them there: the pin does not jump back meanwhile.
    private(set) var placed: [UUID: GeoCoordinate] = [:]
    /// The photos the keyboard moves (arrows nudge, Delete puts back): the pin clicked last, or the one
    /// photo the mode opened for.
    private(set) var picked: [UUID] = []
    /// The picked photos wait for a click on the map to put them there: the way to move a pin without
    /// dragging it. Cleared once they are put down.
    private(set) var armed = false
    /// How far the arrow keys have moved the picked photos, in screen points, since the burst's first
    /// key (which was written at once), until the burst ends.
    private(set) var nudge = CGSize.zero
    /// The photos the arrow keys move in this burst: the burst stays theirs when another pin is picked.
    private(set) var nudgeIDs: [UUID] = []
    /// The burst under way, and the undo manager its one undo step was registered with.
    @ObservationIgnored private(set) var nudgeBurst: UUID?
    @ObservationIgnored private(set) weak var nudgeUndo: UndoManager?
    private(set) var movedCount = 0
    /// Asks the edit row to take the keyboard again, after a click on the map took it away.
    private(set) var focusToken = UUID()
    /// Where the day map stands a photo once moved by so many points on screen; set by the day map.
    @ObservationIgnored var convert: ((UUID, CGSize) -> GeoCoordinate?)?
    @ObservationIgnored var nudgeCommit: Task<Void, Never>?

    func begin(_ scope: Scope, dayKey: String?, frame: [GeoCoordinate], starts: [UUID: GeoCoordinate], picked: [UUID]) {
        self.scope = scope; self.dayKey = dayKey; self.frame = frame; self.starts = starts
        self.picked = picked; armed = !picked.isEmpty
        placed = [:]; movedCount = 0; clearNudge()
        startToken = UUID(); focusToken = UUID()
    }
    func end() {
        scope = nil; dayKey = nil; frame = []; starts = [:]; placed = [:]; picked = []; armed = false
        clearNudge()
    }
    /// The photos the keyboard moves now. With chosen photos a click on the map then puts them there;
    /// in 사진 위치 옮기기 a click on an icon only picks it, so a click on empty map still ends the mode.
    func pick(_ ids: [UUID]) { picked = ids; armed = !ids.isEmpty && scope != .all; focusToken = UUID() }
    func disarm() { armed = false }
    func put(_ places: [UUID: GeoCoordinate]) {
        placed.merge(places) { $1 }; movedCount += places.count; armed = false; focusToken = UUID()
    }
    /// Photos put somewhere outside the mode (a lit move's end pins): their pins stand there meanwhile.
    func hold(_ places: [UUID: GeoCoordinate]) { placed.merge(places) { $1 } }
    /// The library holds these photos' places now: their pins stand by them again.
    func settled(_ ids: some Sequence<UUID>) { for id in ids { placed[id] = nil } }
    func addNudge(_ step: CGSize) { nudge.width += step.width; nudge.height += step.height }
    func takeNudge() -> CGSize { defer { nudge = .zero }; return nudge }
    /// A burst of arrow keys starts for `ids`, its first key already written as `burst`'s undo step.
    func startNudge(_ burst: UUID, ids: [UUID], undo: UndoManager?) {
        clearNudge(); nudgeBurst = burst; nudgeIDs = ids; nudgeUndo = undo
    }
    /// The burst's photos, the rest of its move and its undo manager; the burst is over.
    func takeBurst() -> (ids: [UUID], offset: CGSize, undo: UndoManager?)? {
        guard nudgeBurst != nil else { return nil }
        defer { clearNudge() }
        return (nudgeIDs, nudge, nudgeUndo)
    }
    /// ⌘Z took back `burst`'s first key: the rest of it is not written after the undo.
    func cancelNudge(_ burst: UUID) { if nudgeBurst == burst { clearNudge() } }
    /// The keyboard's move of a photo still under way, to be drawn on its pin.
    func nudge(for ids: some Sequence<UUID>) -> CGSize { ids.contains(where: nudgeIDs.contains) ? nudge : .zero }
    private func clearNudge() {
        nudgeCommit?.cancel(); nudgeCommit = nil
        nudge = .zero; nudgeIDs = []; nudgeBurst = nil; nudgeUndo = nil
    }
    /// A photo's pin, among those the mode moves.
    func moves(_ id: UUID) -> Bool { scope?.contains(id) ?? false }
    /// What the photo icons of the day map are grouped by while the mode is on: the photos that stand on
    /// pins of their own, and where photos were just put.
    var signature: String {
        guard let scope else { return "none" }
        var hasher = Hasher()
        for (id, coordinate) in placed.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            hasher.combine(id); hasher.combine(coordinate.latitude); hasher.combine(coordinate.longitude)
        }
        switch scope {
        case .all: return "all:\(hasher.finalize())"
        case .photos(let ids): return "photos:\(ids.count):\(ids.hashValue):\(hasher.finalize())"
        }
    }

    // MARK: Pure geometry, tested

    /// The arrow keys' step in points: 2, or 10 with ⇧.
    static func nudgeStep(_ direction: (dx: Int, dy: Int), large: Bool) -> CGSize {
        let size: CGFloat = large ? 10 : 2
        return CGSize(width: CGFloat(direction.dx) * size, height: CGFloat(direction.dy) * size)
    }
    /// A bundle dragged as a whole: each photo moves by the bundle's own move, so they keep their
    /// places around one another. Positions that would leave the globe are left out.
    static func moved(_ photos: [UUID: GeoCoordinate], from anchor: GeoCoordinate, to target: GeoCoordinate) -> [UUID: GeoCoordinate] {
        let dLat = target.latitude - anchor.latitude
        var dLon = target.longitude - anchor.longitude
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        return photos.compactMapValues { coordinate in
            var longitude = coordinate.longitude + dLon
            if longitude > 180 { longitude -= 360 } else if longitude < -180 { longitude += 360 }
            return try? GeoCoordinate(latitude: coordinate.latitude + dLat, longitude: longitude)
        }
    }
    /// Where a chosen photo first stands when the map shows it nowhere: between the located photos around
    /// it in time (`PhotoPlaceEditStart`), or by itself when only one is near. Nil when nothing is known.
    static func start(_ coordinates: [GeoCoordinate]) -> GeoCoordinate? {
        let usable = coordinates.filter { !$0.isNullIsland }
        guard let first = usable.first else { return nil }
        guard usable.count > 1 else { return first }
        return GeoMath.interpolate(first, usable[1], fraction: 0.5) ?? first
    }
}
