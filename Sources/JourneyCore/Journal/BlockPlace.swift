import Foundation

/// Where a photo block was taken, for the owner's block edits. Putting a photo into a block (묶음 합치기,
/// 앞/뒤 묶음으로 보내기) says "this photo was taken where the block is": when the block stands at one
/// place, a photo put in it from farther away takes that place as the owner's placement; when the block is
/// spread out (a walk, a drive) or shown spread, nothing moves by itself, and the place along the block at
/// the photo's time is only offered. The block's place is the one the map and the routes stand it at
/// (`RecallPhotoStays`): the photo the owner chose for it, or the centre of its photos that agree. Pure and
/// deterministic; the photos' records are never written here.
public enum BlockPlace {
    /// One photo of a block with the position the map and the route use for it now.
    public struct Photo: Equatable, Sendable {
        public enum Kind: Sendable {
            case gps, estimate
            /// A name the owner gave without moving the photo: it stands at its own position and counts
            /// for the block's place, but only the owner moves it.
            case named
            /// A place the owner set (a pin, a reviewed or confirmed place, a recorded position trusted as
            /// it is): it is in no stay and only the owner moves it.
            case owner
        }
        public let id: UUID
        public let time: Date?
        public let coordinate: GeoCoordinate?
        public let kind: Kind
        /// The reading the map's stay of the block is worked out from (nil: the photo has none, or its
        /// position is only the app's estimate shown for it).
        public let reading: RecallPhotoStays.Sample?
        public init(id: UUID, time: Date?, coordinate: GeoCoordinate?, kind: Kind, reading: RecallPhotoStays.Sample?) {
            self.id = id; self.time = time; self.coordinate = coordinate; self.kind = kind; self.reading = reading
        }
        /// A photo whose position is its own reading.
        public init(id: UUID, time: Date?, coordinate: GeoCoordinate?, kind: Kind) {
            self.init(id: id, time: time, coordinate: coordinate, kind: kind, reading: coordinate.map {
                RecallPhotoStays.Sample(id: id, time: time ?? .distantPast, coordinate: $0, accuracyMeters: nil, reader: "")
            })
        }
        /// Counts for where the block stands on the map (the map leaves the owner's places out of a stay).
        var stayReading: RecallPhotoStays.Sample? { kind == .owner ? nil : reading }
    }

    /// A photo nearer the place than this is within GPS noise of it and is left alone: moving it would not
    /// change the line on the map. 60 m is about the coarse accuracy circle a phone reports indoors.
    public static let strayRadius: Double = 60

    /// How many of a block's readings may stray from the ones that agree while the block still stands at
    /// one place: one in a small block (a bad fix in three), up to three in ten.
    static func allowedStrays(_ readings: Int) -> Int { max(1, readings * 3 / 10) }

    /// The block's one place as the map stands it, or nil when it has none: shown spread, or its photos
    /// do not agree on one place, or too few have a reading. `placement` is the block's map placement.
    public static func place(of block: [Photo], placement: JournalCell.MapPlacement? = nil) -> GeoCoordinate? {
        switch placement {
        case .spread?: return nil
        // The photo the owner said the block was taken at, while it has a reading; else the app's choice.
        case .at(let photo)?:
            if let chosen = block.first(where: { $0.id == photo })?.reading?.coordinate { return chosen }
            return centre(of: block)
        case nil: return centre(of: block)
        }
    }

    /// The centre of the block's readings when they agree on one place: at least two agree, and no more
    /// stray than `allowedStrays`.
    static func centre(of block: [Photo]) -> GeoCoordinate? {
        let readings = block.compactMap(\.stayReading)
        guard readings.count >= 2, let centre = RecallPhotoStays.centre(of: readings), centre.agreeing >= 2,
              readings.count - centre.agreeing <= allowedStrays(readings.count) else { return nil }
        return centre.centre.coordinate
    }

    /// What putting `incoming` into the block `block` (the photos that were in it before) does to where
    /// the incoming photos stand.
    public enum Plan: Equatable, Sendable {
        case nothing
        /// The block stands at `place`: `move` (positions missing or farther than `strayRadius`) take it
        /// now; `offered` stand elsewhere by the owner's own placement or name, so they are only offered it.
        case toPlace(GeoCoordinate, move: [UUID], offered: [UUID])
        /// The block is spread: each photo is offered the place along the block at its time.
        case offer([UUID: GeoCoordinate])

        public var moves: [UUID] { if case .toPlace(_, let move, _) = self { move } else { [] } }
    }

    /// - Parameter placement: the map placement the block has after the edit.
    public static func plan(incoming: [Photo], into block: [Photo], placement: JournalCell.MapPlacement? = nil) -> Plan {
        let incoming = incoming.filter { photo in !block.contains { $0.id == photo.id } }
        guard !incoming.isEmpty else { return .nothing }
        if var place = place(of: block, placement: placement) {
            func strays(from place: GeoCoordinate) -> [Photo] {
                incoming.filter { $0.coordinate.map { GeoMath.distance($0, place) > strayRadius } ?? true }
            }
            var away = strays(from: place)
            if !isChosen(placement, in: block) {
                // The photos that stay where they are stay in the block's stay, so the place is the centre
                // the map works out with them: the photos moved to it then stand exactly where the block does.
                let kept = incoming.filter { photo in photo.kind == .named || !away.contains { $0.id == photo.id } }
                if let centre = RecallPhotoStays.centre(of: (block + kept).compactMap(\.stayReading)) { place = centre.centre.coordinate }
                away = strays(from: place)
            }
            // Several photos that agree on a place of their own are another stop merged in, not "taken here".
            let located = away.filter { $0.kind != .owner }.compactMap(\.reading)
            let otherStop = located.count >= 2 && (RecallPhotoStays.centre(of: located)?.agreeing ?? 0) >= 2
            if !otherStop {
                let move = away.filter { $0.kind == .gps || $0.kind == .estimate }.map(\.id)
                let offered = away.filter { $0.kind == .named || $0.kind == .owner }.map(\.id)
                return move.isEmpty && offered.isEmpty ? .nothing : .toPlace(place, move: move, offered: offered)
            }
        }
        var offers: [UUID: GeoCoordinate] = [:]
        for photo in incoming {
            guard let time = photo.time, let point = point(at: time, along: block) else { continue }
            if photo.coordinate.map({ GeoMath.distance($0, point) > strayRadius }) ?? true { offers[photo.id] = point }
        }
        return offers.isEmpty ? .nothing : .offer(offers)
    }

    /// How far from the block's place a photo of a block the owner made before this rule stands to count as
    /// loose: the distance at which the map stops reading the block as one place (`LibrarySession.ownerStayMeters`).
    public static let looseMeters: Double = 1_000

    /// The photos of an owner's block, made before block edits gave a photo the block's place, that stand
    /// far from where the rest of the block agrees on one place: the app's own readings or estimates only
    /// (a photo the owner placed or named is never touched), as few as a stray fix or two among many that
    /// agree, and not several that agree on a place of their own (another stop). They take the block's
    /// place exactly as photos merged into it do (`plan`), so a block merged long ago bends no route.
    public static func loosePhotos(in block: [Photo], placement: JournalCell.MapPlacement? = nil) -> [UUID] {
        guard let place = place(of: block, placement: placement) else { return [] }
        let loose = block.filter { photo in
            (photo.kind == .gps || photo.kind == .estimate) && (photo.coordinate.map { GeoMath.distance($0, place) > looseMeters } ?? false)
        }
        guard !loose.isEmpty, loose.count <= max(1, block.count / 6) else { return [] }
        let rest = block.filter { photo in !loose.contains { $0.id == photo.id } }
        return plan(incoming: loose, into: rest, placement: placement).moves
    }

    /// The owner chose the photo the block stands at, and it has a reading.
    private static func isChosen(_ placement: JournalCell.MapPlacement?, in block: [Photo]) -> Bool {
        guard case .at(let photo)? = placement else { return false }
        return block.first { $0.id == photo }?.reading != nil
    }

    /// Which of two runs side by side being merged is the block the other's photos were put into: the
    /// one holding the photo the merged block stands at, else the larger (the earlier when they are even).
    public static func mergeSides(_ earlier: [UUID], _ later: [UUID], placement: JournalCell.MapPlacement?) -> (incoming: [UUID], block: [UUID]) {
        if case .at(let photo)? = placement {
            if earlier.contains(photo) { return (later, earlier) }
            if later.contains(photo) { return (earlier, later) }
        }
        return later.count > earlier.count ? (earlier, later) : (later, earlier)
    }

    /// The place along the block's located, timed photos at `time`: between the two taken around it, in
    /// proportion to time; before the first or after the last, that photo's place.
    public static func point(at time: Date, along block: [Photo]) -> GeoCoordinate? {
        let track = block.compactMap { photo in photo.time.flatMap { t in photo.coordinate.map { (t, $0) } } }
            .sorted { $0.0 < $1.0 }
        guard let first = track.first, let last = track.last else { return nil }
        if time <= first.0 { return first.1 }
        if time >= last.0 { return last.1 }
        guard let after = track.firstIndex(where: { $0.0 > time }), after > 0 else { return last.1 }
        let (t0, a) = track[after - 1], (t1, b) = track[after]
        let span = t1.timeIntervalSince(t0)
        let f = span > 0 ? time.timeIntervalSince(t0) / span : 0
        var dLon = b.longitude - a.longitude
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        var lon = a.longitude + f * dLon
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        return try? GeoCoordinate(latitude: a.latitude + f * (b.latitude - a.latitude), longitude: lon)
    }
}
