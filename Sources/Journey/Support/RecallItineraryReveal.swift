import CoreGraphics
import Foundation

/// The row of a day's itinerary that the map's click on a line or a place opens. The click names one
/// piece of the line (a link between two photos, a road, a train ride) and, when that piece was drawn
/// for a move, the move. In order:
/// 1. a move the piece was drawn for: its hop line the piece overlaps most, else a photo group naming
///    it that holds the piece's end, then its start (a place opens its group the same way). Without a
///    time on this day, the move's first hop, else the first group naming it;
/// 2. a hop line the piece overlaps (more than touching it at one end) that stands in front of the
///    row holding the piece's end, as a move between two photo groups does;
/// 3. for a piece inside the group it arrives at, any hop line sharing its time (a move that starts
///    inside that group, whose line stands in front of a later row);
/// 4. the row that holds the piece's end, then its start, else the group it starts after.
/// A move can be larger than the piece clicked (it passes several photo groups): the piece's own
/// time decides, never the move found at its middle. Only a piece of no length (a join from a photo
/// to a drawn route) takes a hop it only touches.
enum RecallRevealTarget {
    /// What the map's click asks for: the clicked piece's time and the move it was drawn for, if any.
    struct Piece: Equatable {
        let span: DateInterval
        let movementID: UUID?
    }
    struct Hop {
        let key: String
        /// The move the hop is; nil for a route the owner drew where the app found no move.
        let movementID: UUID?
        let start: Date
        let end: Date
        /// The row the hop's line stands in front of; nil after the day's last row.
        let before: String?
    }
    struct Row {
        let id: String
        let start: Date
        var end: Date
        /// The moves and places the row's photo groups stand for.
        let sources: Set<UUID>
        /// Whether hop lines can stand in front of it: a photo group of the day's own time.
        var takesHops = true
        init(id: String, start: Date, end: Date? = nil, sources: Set<UUID>, takesHops: Bool = true) {
            self.id = id; self.start = start; self.end = max(start, end ?? start); self.sources = sources; self.takesHops = takesHops
        }
        func holds(_ time: Date) -> Bool { start <= time && time <= end }
    }
    /// `movementID`: the move the clicked piece was drawn for, if any. `span`: the piece's time, when it
    /// touches this day. `rows` are in time order.
    static func row(hops: [Hop], rows: [Row], movementID: UUID?, span: DateInterval?) -> String? {
        func overlap(_ hop: Hop, _ span: DateInterval) -> TimeInterval { min(hop.end, span.end).timeIntervalSince(max(hop.start, span.start)) }
        // A piece of no length lies on the hop it touches; any other must share time with the hop.
        func overlaps(_ hop: Hop, _ span: DateInterval) -> Bool { span.duration > 0 ? overlap(hop, span) > 0 : overlap(hop, span) >= 0 }
        func most(_ hops: [Hop], _ span: DateInterval) -> Hop? {
            hops.filter { overlaps($0, span) }.max { overlap($0, span) < overlap($1, span) }
        }
        if let id = movementID {
            let ofMove = hops.filter { $0.movementID == id }
            guard let span else {
                return ofMove.first?.key ?? rows.first { $0.sources.contains(id) }?.id
            }
            if let hop = most(ofMove, span) { return hop.key }
            // No hop of the move shares the piece's time: a group naming the move that holds the piece.
            let naming = rows.filter { $0.sources.contains(id) }
            if let row = naming.first(where: { $0.holds(span.end) }) ?? naming.first(where: { $0.holds(span.start) }) { return row.id }
        }
        guard let span else { return nil }
        // The row the piece arrives at: the one holding its end, or the next after it.
        let arrival = rows.first { $0.takesHops && $0.end >= span.end }?.id
        if let hop = most(hops.filter { $0.before == arrival }, span) { return hop.key }
        // A piece lying wholly inside the photo group it arrives at, sharing time with a hop line placed
        // in front of a later row (a move that starts inside the group): the line, not the group's photos.
        if span.duration > 0, rows.contains(where: { $0.id == arrival && $0.start <= span.start }),
           let hop = most(hops, span) { return hop.key }
        return (rows.first { $0.id == arrival && $0.holds(span.end) } ?? rows.first { $0.holds(span.end) } ?? rows.first { $0.holds(span.start) }
            ?? rows.last { $0.start <= span.start } ?? rows.first)?.id
    }
}

/// Which of the map's requests (to show a move, or a photo) the itinerary already brought into view, and
/// in which list. A request is answered once. Only the list that answered it, built again later (the
/// vertical layout rebuilds its list to jump to the request's day), answers it again: another list (the
/// other layout, another day of the horizontal one, the list built anew on coming back to the trip) does
/// not, nor any list once the owner scrolled or another request came.
struct RecallRevealLedger: Equatable {
    /// A scroll view the itinerary lists days in, and how many times it was built again to jump to a day.
    struct List: Equatable {
        let host: String
        var generation = 0
    }
    struct Answer: Equatable {
        let request: UUID
        let list: List
    }
    private(set) var answered: Answer?
    private(set) var expired: UUID?
    /// Whether `list` still has `request` to bring into view.
    func isOpen(_ request: UUID?, in list: List) -> Bool {
        guard let request, request != expired else { return false }
        guard let answered, answered.request == request else { return true }
        return answered.list.host == list.host && list.generation > answered.list.generation
    }
    mutating func answer(_ request: UUID, in list: List) { answered = Answer(request: request, list: list) }
    /// No list answers `request` any more.
    mutating func expire(_ request: UUID?) { if let request { expired = request } }
}

/// Whether a view of `size` shows enough of itself in its scroll view, whose visible part is `bounds`
/// in the view's own space, that bringing it into view would move something the owner can already
/// see: half of it, or 120 points. The top `topInset` of the scroll view is under the day's pinned
/// header and does not count.
enum RecallVisibility {
    static func shows(size: CGSize, in bounds: CGRect, topInset: CGFloat = 0) -> Bool {
        let inset = min(max(0, topInset), bounds.height)
        let open = CGRect(x: bounds.minX, y: bounds.minY + inset, width: bounds.width, height: bounds.height - inset)
        let shown = CGRect(origin: .zero, size: size).intersection(open)
        return !shown.isNull && shown.height >= min(120, size.height / 2)
    }
    /// Whether a view of `size` lies within one screen above or below the visible part of its scroll
    /// view: close enough to decode its photo before the owner gets there.
    static func isNear(size: CGSize, in bounds: CGRect) -> Bool {
        bounds.minY - bounds.height <= size.height && 0 <= bounds.maxY + bounds.height
    }
}

/// Where the itinerary's jump for a map request lands, in the middle of the list: a hop's line, the
/// photo itself (every photo shown large), or a preview group's large photo, which shows the chosen one.
enum RecallRevealJump: Equatable {
    case row(String)
    case photo(UUID)
    case largePhoto(group: UUID)
    /// What a jump to `row` centers: in a photo group whose first photo is `firstPhoto`, the photo asked
    /// for when every photo is shown large, else the group's large photo; a hop's line otherwise.
    static func target(row: String, firstPhoto: UUID?, photo: UUID?, continuous: Bool) -> Self {
        guard let firstPhoto else { return .row(row) }
        return continuous ? .photo(photo ?? firstPhoto) : .largePhoto(group: firstPhoto)
    }
}

/// Scroll id of a preview group's large photo, whichever photo it shows: stable, so changing the photo
/// keeps its view and keyboard focus, and distinct from the strip's thumbnail ids.
struct RecallLargePhotoSlot: Hashable { let group: UUID }

/// Scroll id of one piece of a day's itinerary: a row with the hop lines and writing in front of it, or
/// (`row` nil) what comes after the day's last row. The day builds its pieces only near the screen, and
/// the list always finds a piece, built or not; a hop line or photo inside one is found once it is built.
struct RecallRowSlot: Hashable {
    let day: String
    let row: String?
    /// The piece holding `key`: a row's own piece, the piece of the row a hop's line stands in front of,
    /// else the day's end, where the hops after its last row stand.
    static func holding(_ key: String, day: String, rows: [String], hopsBefore: [Int: [String]]) -> Self {
        if rows.contains(key) { return .init(day: day, row: key) }
        if let index = hopsBefore.first(where: { $0.value.contains(key) })?.key, rows.indices.contains(index) {
            return .init(day: day, row: rows[index])
        }
        return .init(day: day, row: nil)
    }
}
