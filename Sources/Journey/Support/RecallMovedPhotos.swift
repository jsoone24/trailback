import SwiftUI
import JourneyCore

/// The photos a trip map stands on the road it draws instead of where they were recorded (the record
/// lay on the other carriageway or the far bank; `RecallPhotoDisplayPosition`). One answer for the
/// photo groups, the photo links, 지도에서 보기 and the map that follows the chosen photo, so the icon,
/// the line and the camera never disagree. Made once per change of the trip's data from what was read
/// with the map; nothing here reads the library.
struct RecallMovedPhotos: Equatable {
    /// The moves that hold now, by photo.
    let byPhoto: [UUID: RoadPositionAdjustment]
    /// Changes whenever a move does, for the keys of what is derived from the displayed positions.
    let signature: Int

    static let none = RecallMovedPhotos(byPhoto: [:], signature: 0)

    private init(byPhoto: [UUID: RoadPositionAdjustment], signature: Int) { self.byPhoto = byPhoto; self.signature = signature }

    /// - Parameters:
    ///   - adjustments: the moves of the drawn roads, by photo, as read with the map.
    ///   - trusted: photos whose recorded position the owner chose to keep.
    ///   - estimated: photos the map already stands at an estimated position.
    init(_ adjustments: [UUID: RoadPositionAdjustment], photos: [TripPhotoMoment], trusted: Set<UUID> = [], estimated: Set<UUID> = []) {
        guard !adjustments.isEmpty else { self = .none; return }
        var kept: [UUID: RoadPositionAdjustment] = [:]
        // An estimated photo a drawn route put where its time falls stands there, not at its estimate.
        let estimated = estimated.subtracting(RecallPhotoDisplayPosition.placedOnRouteByTime(adjustments, estimated: estimated))
        for photo in photos where !estimated.contains(photo.id) {
            kept[photo.id] = RecallPhotoDisplayPosition.current(adjustments[photo.id], for: photo, trusted: trusted.contains(photo.id))
        }
        var hasher = Hasher()
        for (id, move) in kept.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            hasher.combine(id)
            for coordinate in [move.recorded, move.placed] { hasher.combine(coordinate.latitude); hasher.combine(coordinate.longitude) }
        }
        self.init(byPhoto: kept, signature: kept.isEmpty ? 0 : hasher.finalize())
    }

    /// Where the map stands the photo: on the drawn road when a move holds for it, else where it records.
    func coordinate(of photo: TripPhotoMoment) -> GeoCoordinate? { byPhoto[photo.id]?.placed ?? photo.coordinate }

    /// Photos moved from a reading no road reaches in its time to where their time falls on the road:
    /// drawn as inferred positions, like an estimate.
    var unreachable: Set<UUID> { Set(byPhoto.filter { $0.value.reason == .unreachable }.keys) }
    /// Photos moved to where their time falls on a drawn route (a reading no road reaches, or a stale or
    /// repeated one): inferred positions.
    var placedByTime: Set<UUID> { Set(byPhoto.filter { $0.value.basis == .timeInterpolated }.keys) }

    /// The photo as the map groups and draws it. A photo with no move is handed back as it is.
    func displayed(_ photo: TripPhotoMoment) -> TripPhotoMoment {
        guard let placed = byPhoto[photo.id]?.placed else { return photo }
        return TripPhotoMoment(photoID: photo.photoID, time: photo.time, coordinate: placed, locationBasis: photo.locationBasis,
            clockRevisionID: photo.clockRevisionID, locationRevisionID: photo.locationRevisionID, manualAnchor: photo.manualAnchor)
    }

    /// What the map draws beside a moved photo while it is looked at: where it was recorded, joined to
    /// where it stands.
    struct Mark: Equatable {
        let photoID: UUID
        let recorded: GeoCoordinate
        let placed: GeoCoordinate
        let meters: Double
        /// "기록 위치에서 31m 옮김": what the photo's own label adds.
        var label: String { RecallMovedPhotos.label(meters: meters) }

        /// Whether the ring at the recorded position stands clear of the photo's own icon at this zoom,
        /// so the move can be told from the icon. Closer in than that the ring would lie on or under the
        /// icon; the map then draws neither ring nor line, and the icon's own label still tells the move.
        /// The icon stands on its position by its bottom edge: a camera dot above it, or a thumbnail.
        /// - Parameters:
        ///   - metresPerPoint: ground metres across one screen point (the map's zoom step; the exact
        ///     zoom may show up to `zoomSlack` times as much ground, which is allowed for).
        ///   - heading: the compass direction at the top of the map, in degrees.
        func clearsIcon(metresPerPoint: Double, heading: Double = 0, thumbnail: Bool) -> Bool {
            guard metresPerPoint.isFinite, metresPerPoint > 0, meters > 0 else { return false }
            let north = (recorded.latitude - placed.latitude) * 111_320
            let east = (recorded.longitude - placed.longitude) * 111_320 * cos(placed.latitude * .pi / 180)
            let turn = heading * .pi / 180, scale = 1 / (metresPerPoint * Self.zoomSlack)
            // Points right of and above the icon's foot.
            let x = (east * cos(turn) - north * sin(turn)) * scale, y = (east * sin(turn) + north * cos(turn)) * scale
            let reach = Self.ringRadius + Self.gap
            if thumbnail {
                return abs(x) >= Self.thumbnail.width / 2 + reach || y <= -reach || y >= Self.thumbnail.height + reach
            }
            return hypot(x, y - Self.dotRadius) >= Self.dotRadius + reach
        }
        static let ringRadius = 4.5
        /// Points of map left between the ring and the icon.
        static let gap = 3.0
        /// The camera dot: a 13 pt glyph with 5 pt around it.
        static let dotRadius = 14.0
        /// The room a thumbnail pin takes at its widest and tallest (with a place name).
        static let thumbnail = (width: 120.0, height: 104.0)
        /// The exact zoom shows up to this much more ground per point than its step says (`RecallMapProjection`).
        static let zoomSlack = 1.225
    }

    static func label(meters: Double) -> String {
        if meters < 1 { return String(localized: "기록 위치에서 1m 미만 옮김") }
        if meters >= 1_000 { return String(localized: "기록 위치에서 \(String(format: "%.1f", meters / 1_000))km 옮김") }
        return String(localized: "기록 위치에서 \(String(describing: Int(meters.rounded())))m 옮김")
    }

    /// "기록 위치에서 31m 옮김" for each moved photo among these: what a photo group's own label adds.
    /// Empty for a group with no moved photo, which is nearly every group.
    func labels(of photos: [UUID]) -> [UUID: String] {
        guard !byPhoto.isEmpty else { return [:] }
        var labels: [UUID: String] = [:]
        for id in photos { if let move = byPhoto[id] { labels[id] = Self.label(meters: move.movedMeters) } }
        return labels
    }
    /// The words a group's label adds: those of the one photo the group stands for (`focusedPhoto`).
    static func label(_ labels: [UUID: String], group: [UUID], selected: UUID?) -> String? {
        labels.isEmpty ? nil : focusedPhoto(of: group, selected: selected).flatMap { labels[$0] }
    }

    /// The one photo a group under the pointer stands for: its only photo, or the chosen photo when it
    /// is one of several. A group of several with none chosen points at no single photo.
    static func focusedPhoto(of group: [UUID], selected: UUID?) -> UUID? {
        if group.count == 1 { return group[0] }
        return selected.flatMap { group.contains($0) ? $0 : nil }
    }

    /// The mark for the photo looked at: the one under the pointer, else the chosen one. Nil unless
    /// that photo was moved.
    func mark(hovered: UUID?, selected: UUID?) -> Mark? {
        for id in [hovered, selected] {
            guard let id, let move = byPhoto[id] else { continue }
            return Mark(photoID: id, recorded: move.recorded, placed: move.placed, meters: move.movedMeters)
        }
        return nil
    }
}

/// Which moved photo a trip map shows the recorded position of. Kept apart from the map view: the map
/// reads `mark` only, which changes when the photo looked at was moved (or stops being looked at), so
/// choosing or pointing at any other photo draws nothing of the map again.
@MainActor @Observable
final class RecallMovedPhotoFocus {
    private(set) var mark: RecallMovedPhotos.Mark?
    @ObservationIgnored private var moves = RecallMovedPhotos.none
    @ObservationIgnored private var selected: UUID?
    /// The photo group under the pointer, by its id on the map.
    @ObservationIgnored private var hovered: (group: String, photos: [UUID])?

    /// The trip's moves were read anew, or the map appeared.
    func show(_ moves: RecallMovedPhotos, selected: UUID?) {
        self.moves = moves; self.selected = selected
        refresh()
    }
    /// The photo chosen on the map or in the itinerary.
    func select(_ id: UUID?) {
        selected = id
        refresh()
    }
    /// The pointer came onto a photo group of the map, or left it. Leaving a group the pointer is no
    /// longer on (it already reached the next one) changes nothing.
    func hover(group: String, photos: [UUID], inside: Bool) {
        if inside { hovered = (group, photos) } else if hovered?.group == group { hovered = nil } else { return }
        refresh()
    }
    private func refresh() {
        let next = moves.mark(hovered: hovered.flatMap { RecallMovedPhotos.focusedPhoto(of: $0.photos, selected: selected) }, selected: selected)
        if next != mark { mark = next }
    }
}

/// Where a moved photo was recorded: a small hollow ring, quiet beside the photo's own icon. Drawing
/// only: it takes no pointer and no click from the icon it explains, and the icon's own label tells
/// the distance.
struct RecallRecordedPositionMark: View {
    var body: some View {
        Circle().strokeBorder(.secondary, lineWidth: 1.5)
            .background(.background.opacity(0.7), in: .circle)
            .frame(width: RecallMovedPhotos.Mark.ringRadius * 2, height: RecallMovedPhotos.Mark.ringRadius * 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
