import Foundation

/// A day's photo blocks are runs of its photos in capture order. The app's groups (`RecallPhotoEpisodes`)
/// make the runs the owner has not touched; a block the owner made (a record cell holding photos that is
/// not the itinerary's own, `isRun`) covers its photos from the first to the last and cuts any app group
/// it lies in. Every run stays where its first photo was taken in time.
public enum JournalPhotoRuns {
    public enum Run: Equatable, Sendable {
        /// Photos the app's group `groupIndex` shows on its own: the whole group, or the part of it an
        /// owner's block left before or after itself.
        case app(photoIDs: [UUID], groupIndex: Int)
        /// One of the owner's blocks, with the photos of it the day shows, in capture order.
        case owner(cellID: UUID, photoIDs: [UUID])
        public var photoIDs: [UUID] {
            switch self { case .app(let ids, _), .owner(_, let ids): ids }
        }
        public var cellID: UUID? { if case .owner(let id, _) = self { id } else { nil } }
    }

    /// A block of the record that holds photos and is not the itinerary's own photo group: the owner's
    /// photo block, or a block the app made around a route (a ferry crossing) with its photos.
    public static func isRun(_ cell: JournalCell) -> Bool { !cell.photoIDs.isEmpty && !cell.isItineraryPhotos }

    /// The day's runs in capture order. `dayPhotoIDs`: the photos the day shows, in capture order.
    /// `groups`: the app's groups of those photos, in the same order. `cells`: the day's record.
    public static func runs(dayPhotoIDs: [UUID], groups: [[UUID]], cells: [JournalCell]) -> [Run] {
        var position: [UUID: Int] = [:]
        for (index, id) in dayPhotoIDs.enumerated() where position[id] == nil { position[id] = index }
        var groupOf: [UUID: Int] = [:]
        for (index, ids) in groups.enumerated() { for id in ids where groupOf[id] == nil { groupOf[id] = index } }
        var placed: [(first: Int, run: Run)] = [], owned = Set<UUID>(), boundaries = Set<Int>()
        for cell in cells where isRun(cell) {
            let shown = cell.photoIDs.filter { position[$0] != nil && !owned.contains($0) }.sorted { position[$0]! < position[$1]! }
            guard let first = shown.first, let last = shown.last else { continue }
            owned.formUnion(shown)
            placed.append((position[first]!, .owner(cellID: cell.id, photoIDs: shown)))
            boundaries.insert(position[first]!); boundaries.insert(position[last]! + 1)
        }
        var current: [UUID] = [], currentGroup = -1, currentFirst = 0, last = -1
        func flush() {
            if !current.isEmpty { placed.append((currentFirst, .app(photoIDs: current, groupIndex: currentGroup))) }
            current = []
        }
        for (index, id) in dayPhotoIDs.enumerated() {
            guard !owned.contains(id), let group = groupOf[id] else { continue }
            // An owner's block that starts or ends between two photos of a group cuts the group there.
            let cut = !current.isEmpty && (last + 1...index).contains { boundaries.contains($0) }
            if group != currentGroup || cut { flush(); currentGroup = group; currentFirst = index }
            current.append(id); last = index
        }
        flush()
        return placed.sorted { $0.first < $1.first }.map(\.run)
    }

    /// Why the photos `chosen` (a stretch of the day's shown photos) cannot make one block, or nil when
    /// they can: they only partly cover a block of the owner's they do not lie inside, or they are one already.
    public static func makeRunRefusal(_ chosen: Set<UUID>, runs: [Run]) -> String? {
        let touched = runs.filter { $0.cellID != nil && !chosen.isDisjoint(with: $0.photoIDs) }
        let inside = touched.filter { Set($0.photoIDs).isSubset(of: chosen) }
        if inside.count < touched.count, !(touched.count == 1 && chosen.isSubset(of: touched[0].photoIDs)) {
            return String(localized: "다른 묶음과 일부만 겹칩니다. 그 묶음 안에서 고르거나 묶음 전체를 고르세요.")
        }
        if inside.count == 1, touched.count == 1, Set(inside[0].photoIDs) == chosen { return String(localized: "이미 한 묶음입니다.") }
        return nil
    }
}

/// What the day shows, for the blocks' edits: its photos in capture order, the app's groups of them and
/// their capture times. `times` holds only the photos this day keeps (shown or hidden from it); a photo
/// of the record shown on another day has none, so it never stands inside one of this day's blocks.
public struct JournalPhotoDay: Sendable {
    public let photoIDs: [UUID]
    public let groups: [[UUID]]
    public let times: [UUID: Date]
    public init(photoIDs: [UUID], groups: [[UUID]], times: [UUID: Date]) {
        self.photoIDs = photoIDs; self.groups = groups; self.times = times
    }
    /// The day once photos moved in the itinerary have the times `moved` gives them: those photos (also
    /// one coming from another day) stand at their new place in capture order, outside the app's groups,
    /// which are worked out again from their new time and place.
    public func retimed(_ moved: [UUID: Date]) -> JournalPhotoDay {
        var merged = times
        for (id, time) in moved { merged[id] = time }
        let known = Set(photoIDs)
        let all = photoIDs + moved.keys.filter { !known.contains($0) }.sorted { $0.uuidString < $1.uuidString }
        let timed = all.filter { merged[$0] != nil }.sorted { (merged[$0]!, $0.uuidString) < (merged[$1]!, $1.uuidString) }
        return JournalPhotoDay(photoIDs: timed + all.filter { merged[$0] == nil },
            groups: groups.map { $0.filter { moved[$0] == nil } }.filter { !$0.isEmpty }, times: merged)
    }
}

/// Where photos moved in the itinerary (일정에서 옮기기) are let go: inside a block of the owner's, inside
/// one of the app's groups (whose photos, `photoIDs`, then become a block of the owner's with them, as the
/// landing box says), or between blocks, where the app's grouping takes them by their new time and place.
public enum JournalLanding: Equatable, Sendable {
    case owner(UUID)
    case app(photoIDs: [UUID])
    case between
}

extension JournalNotebook {
    public enum RunDirection: Sendable { case previous, next }

    /// "여기서 새 묶음 시작": the run holding `photoID` ends before it, and that photo and those after it
    /// in the run make a block of their own.
    /// How the map shows the photos of the block holding `photoID`; a block the app made becomes the
    /// owner's first, so the choice has a record to live in.
    public mutating func setMapPlacement(_ placement: JournalCell.MapPlacement?, forRunHolding photoID: UUID, in day: JournalPhotoDay) throws {
        var run = runs(in: day).first { $0.photoIDs.contains(photoID) }
        if case .app(let ids, _)? = run, let first = ids.first, let last = ids.last {
            try makeRun(from: first, to: last, in: day)
            run = runs(in: day).first { $0.photoIDs.contains(photoID) }
        }
        guard let cellID = run?.cellID, var cell = cells.first(where: { $0.id == cellID }) else { throw Self.runError(String(localized: "이 사진이 든 묶음을 찾을 수 없습니다.")) }
        cell.mapPlacement = placement
        try update(cell)
    }

    public mutating func cutRun(at photoID: UUID, in day: JournalPhotoDay) throws {
        try normalize(times: day.times)
        let runs = runs(in: day)
        guard let index = runs.firstIndex(where: { $0.photoIDs.contains(photoID) }) else { throw Self.runError(String(localized: "이 사진이 든 묶음을 찾을 수 없습니다.")) }
        let run = runs[index]
        guard run.photoIDs.first != photoID else { throw Self.runError(String(localized: "이 사진에서 이미 묶음이 시작합니다.")) }
        try requireRecord([photoID])
        try applyRuns(times: day.times) { cells, order in
            let from = order[photoID]!
            switch run {
            case .owner(let cellID, _):
                let cell = cells.first { $0.id == cellID }!
                let tail = cell.photoIDs.filter { order[$0]! >= from }
                Self.take(Set(tail), from: &cells)
                // The new block is shown on the map as the block was.
                var block = Self.ownerBlock(tail)
                block.mapPlacement = Self.placement(cell.mapPlacement, for: tail)
                cells.append(block)
            case .app(let ids, _):
                let to = ids.lazy.filter { order[$0] != nil }.map { order[$0]! }.max() ?? from
                try Self.assign(from...to, to: nil, in: &cells, order: order)
            }
        }
    }

    /// "고른 사진까지 N장을 새 묶음으로": every photo the day shows from `first` to `last` (and those hidden
    /// between them) makes one block. A block of the owner's lying wholly inside goes into it, its writing
    /// too; one the range only partly covers keeps its photos, unless the range lies inside it, which then
    /// comes apart around the range.
    public mutating func makeRun(from first: UUID, to last: UUID, in day: JournalPhotoDay) throws {
        guard var a = day.photoIDs.firstIndex(of: first), var b = day.photoIDs.firstIndex(of: last) else { throw Self.runError(String(localized: "고른 사진을 이날 일정에서 찾을 수 없습니다.")) }
        if a > b { swap(&a, &b) }
        let range = Array(day.photoIDs[a...b])
        try requireRecord(range)
        try normalize(times: day.times)
        let chosen = Set(range)
        let runs = runs(in: day)
        if let refusal = JournalPhotoRuns.makeRunRefusal(chosen, runs: runs) { throw Self.runError(refusal) }
        let touched = runs.filter { $0.cellID != nil && !chosen.isDisjoint(with: $0.photoIDs) }
        let inside = touched.filter { Set($0.photoIDs).isSubset(of: chosen) }
        if inside.count < touched.count, let host = touched[0].cellID {
            // The range lies inside one of the owner's blocks: it comes apart before and after the range.
            try applyRuns(times: day.times) { cells, order in
                let lo = order[range[0]]!, hi = order[range[range.count - 1]]!
                let cell = cells.first { $0.id == host }!
                let chosen = cell.photoIDs.filter { (lo...hi).contains(order[$0]!) }
                let parts = [cell.photoIDs.filter { order[$0]! < lo }, chosen, cell.photoIDs.filter { order[$0]! > hi }].filter { !$0.isEmpty }
                Self.take(Set(parts.dropFirst().flatMap { $0 }), from: &cells)
                // The part after the range is still the block's and is shown on the map as it was; the range is new.
                cells += parts.dropFirst().map { part in
                    var block = Self.ownerBlock(part)
                    if part != chosen { block.mapPlacement = Self.placement(cell.mapPlacement, for: part) }
                    return block
                }
            }
            return
        }
        try applyRuns(times: day.times) { cells, order in
            let lo = range.compactMap { order[$0] }.min()!, hi = range.compactMap { order[$0] }.max()!
            let target = inside.first?.cellID
            for absorbed in inside.dropFirst().compactMap(\.cellID) { try Self.absorb(absorbed, into: target!, in: &cells) }
            try Self.assign(lo...hi, to: target, in: &cells, order: order)
        }
    }

    /// "묶음 합치기": the run holding `photoID` and the next run in time become one block. Two of the app's
    /// runs make a new block of the owner's; an owner's block takes in an app run beside it; of two blocks
    /// of the owner's the first keeps its title, and the second's title and text follow its text.
    public mutating func mergeRun(withNext photoID: UUID, in day: JournalPhotoDay) throws {
        try normalize(times: day.times)
        let runs = runs(in: day)
        guard let index = runs.firstIndex(where: { $0.photoIDs.contains(photoID) }), index + 1 < runs.count else {
            throw Self.runError(String(localized: "바로 뒤에 합칠 사진 묶음이 없습니다."))
        }
        let first = runs[index], second = runs[index + 1]
        try requireRecord(first.photoIDs + second.photoIDs)
        try applyRuns(times: day.times) { cells, order in
            let ids = (first.photoIDs + second.photoIDs).compactMap { order[$0] }
            if let a = first.cellID, let b = second.cellID { try Self.absorb(b, into: a, in: &cells) }
            try Self.assign(Self.span(ids.min(), ids.max()), to: first.cellID ?? second.cellID, in: &cells, order: order)
        }
    }

    /// "앞 묶음으로 보내기" / "뒤 묶음으로 보내기", or photos dragged onto the run beside them: photos at the
    /// start (or end) of their run go to the run before (or after) it, so only the boundary between the
    /// two moves. An app group that has to take photos of another group becomes a block of the owner's.
    public mutating func shiftEdge(_ photoIDs: [UUID], toward direction: RunDirection, in day: JournalPhotoDay) throws {
        try normalize(times: day.times)
        let runs = runs(in: day), moving = Set(photoIDs)
        guard !moving.isEmpty, let index = runs.firstIndex(where: { !moving.isDisjoint(with: $0.photoIDs) }),
              moving.isSubset(of: runs[index].photoIDs) else { throw Self.runError(String(localized: "한 묶음의 사진만 옮길 수 있습니다.")) }
        let source = runs[index]
        let edge = direction == .previous ? Array(source.photoIDs.prefix(moving.count)) : Array(source.photoIDs.suffix(moving.count))
        guard Set(edge) == moving else { throw Self.runError(String(localized: "묶음의 맨 앞이나 맨 끝 사진만 옆 묶음으로 옮길 수 있습니다.")) }
        let target = direction == .previous ? index - 1 : index + 1
        guard runs.indices.contains(target) else { throw Self.runError(direction == .previous ? String(localized: "앞에 묶음이 없습니다.") : String(localized: "뒤에 묶음이 없습니다.")) }
        try requireRecord(photoIDs)
        let destination = runs[target]
        var groupOf: [UUID: Int] = [:]
        for (group, ids) in day.groups.enumerated() { for id in ids where groupOf[id] == nil { groupOf[id] = group } }
        try applyRuns(times: day.times) { cells, order in
            let moved = edge.compactMap { order[$0] }
            if let host = destination.cellID {
                // The owner's block beside them takes them, and whatever lies hidden between. Its photos
                // without a time this day (shown on another day) stand nowhere in the day.
                let held = cells.first { $0.id == host }!.photoIDs.filter { day.times[$0] != nil }.compactMap { order[$0] }
                let range = try direction == .previous ? Self.span(held.max().map { $0 + 1 }, moved.max()) : Self.span(moved.min(), held.min().map { $0 - 1 })
                try Self.assign(range, to: host, in: &cells, order: order, from: source.cellID)
            } else if case .app(_, let group) = destination, let owner = source.cellID, edge.allSatisfy({ groupOf[$0] == group }) {
                // Photos of the app's group beside the block go back to it.
                let cell = cells.first { $0.id == owner }!
                let back = cell.photoIDs.filter { direction == .previous ? order[$0]! <= moved.max()! : order[$0]! >= moved.min()! }
                Self.release(back, from: &cells, order: order)
            } else {
                // The app's run beside them takes photos of another group: together they make a block.
                let other = destination.photoIDs.compactMap { order[$0] }
                guard !other.isEmpty else { throw Self.runError(String(localized: "다른 날에 찍은 사진의 묶음으로는 옮길 수 없습니다.")) }
                let range = try direction == .previous ? Self.span(other.min(), moved.max()) : Self.span(moved.min(), other.max())
                try Self.assign(range, to: nil, in: &cells, order: order, from: source.cellID)
            }
        }
    }

    /// 일정에서 옮기기: photos of `day` (the day as the itinerary shows it) given the new times `moved`
    /// (none when they stay where they stand) land `where`. They leave the owner's blocks they were in (a
    /// block left without photos becomes a memo when it holds writing, and goes when it holds nothing),
    /// then join the owner's block they were let go in, or make one with the app's group they were let go
    /// in, or go back to the app's groups. Photos the record does not hold (taken on another day) are
    /// placed by their time alone; with none of its own among them the record refuses.
    /// Memos and the gap: `following` are the owner's memos drawn above the gap's line, which stand in
    /// front of the landed photos afterwards; `preceding` those drawn under it, in front of `next` (the
    /// photo after the gap; nil at the day's end), which stay there even when a landed photo was the one
    /// they stood before. A memo named in neither stays in front of the photo it stood before.
    public mutating func land(_ photoIDs: [UUID], at landing: JournalLanding, in day: JournalPhotoDay, moved: [UUID: Date],
                              following: [UUID] = [], preceding: [UUID] = [], next: UUID? = nil) throws {
        let held = Set(self.photoIDs)
        let moving = photoIDs.filter(held.contains)
        guard !moving.isEmpty else { try requireRecord(photoIDs); return }
        // The blocks as the itinerary shows them, so a block it shows split (and named by its part) is found.
        try normalize(times: day.times)
        let target: UUID? = if case .owner(let id) = landing { id } else { nil }
        if let target, !cells.contains(where: { $0.id == target && JournalPhotoRuns.isRun($0) }) {
            throw Self.runError(String(localized: "사진을 넣을 묶음을 찾을 수 없습니다."))
        }
        let anchoring = { (order: [UUID: Int]) -> [UUID: UUID?] in
            var result: [UUID: UUID?] = [:]
            if next.map({ order[$0] != nil }) ?? true { for id in preceding { result[id] = .some(next) } }
            if let first = moving.filter({ order[$0] != nil }).min(by: { order[$0]! < order[$1]! }) {
                for id in following { result[id] = .some(first) }
            }
            return result
        }
        try applyRuns(times: day.retimed(moved).times, anchoring: anchoring) { cells, order in
            let set = Set(moving)
            let sources = cells.filter { JournalPhotoRuns.isRun($0) && $0.id != target && !set.isDisjoint(with: $0.photoIDs) }.map(\.id)
            switch landing {
            case .owner(let host):
                Self.take(set, from: &cells)
                let index = cells.firstIndex { $0.id == host }!
                cells[index].photoIDs += moving
                cells[index].origin = .human; cells[index].ownerRun = true
            case .app(let group):
                Self.release(moving, from: &cells, order: order)
                let members = (group.filter { held.contains($0) } + moving).compactMap { order[$0] }
                try Self.assign(Self.span(members.min(), members.max()), to: nil, in: &cells, order: order)
            case .between:
                Self.release(moving, from: &cells, order: order)
            }
            for id in sources {
                if let index = cells.firstIndex(where: { $0.id == id }), cells[index].photoIDs.isEmpty { Self.dissolve(at: index, in: &cells) }
            }
        }
    }

    /// "묶음 풀기": the block's photos go back to the app's groups at their own time; its writing stays,
    /// as a memo in front of its first photo.
    public mutating func unmakeRun(cellID: UUID, times: [UUID: Date]) throws {
        try normalize(times: times)
        guard let cell = cells.first(where: { $0.id == cellID }), JournalPhotoRuns.isRun(cell) else { throw Self.runError(String(localized: "풀 사진 묶음을 찾을 수 없습니다.")) }
        try applyRuns(times: times) { cells, order in Self.release(cell.photoIDs, from: &cells, order: order) }
    }

    /// The record with every block of the owner's a contiguous run again, in capture order. A capture time
    /// corrected since can leave a block's photos apart: the block comes apart there, and its title and
    /// text stay with its first part. A record with no such block comes back as it is.
    public func normalizedRuns(times: [UUID: Date]) throws -> JournalNotebook {
        guard cells.contains(where: JournalPhotoRuns.isRun) else { return self }
        var next = self
        try next.applyRuns(times: times, emptiesBlocks: false) { _, _ in }
        return next
    }

    /// The record's blocks in the order the itinerary shows them: blocks of photos where their first photo
    /// was taken, each memo in front of the photo it stood before. The book prints them in this order.
    public func cellsInCaptureOrder(times: [UUID: Date]) -> [JournalCell] {
        guard cells.contains(where: JournalPhotoRuns.isRun) else { return cells }
        var next = self
        return (try? next.applyRuns(times: times, emptiesBlocks: false) { _, _ in }).map { next.cells } ?? cells
    }

    /// Every edit of the runs starts from the record normalized for the day's times: a time corrected
    /// while the record is open must not leave a block's photos apart under the edit.
    private mutating func normalize(times: [UUID: Date]) throws { self = try normalizedRuns(times: times) }

    /// The day's runs for this record.
    public func runs(in day: JournalPhotoDay) -> [JournalPhotoRuns.Run] {
        JournalPhotoRuns.runs(dayPhotoIDs: day.photoIDs, groups: day.groups, cells: cells)
    }

    // MARK: - Applying an edit

    /// Each photo's place in the record's capture order: by time (then id), photos without a time after.
    static func captureOrder(_ cells: [JournalCell], times: [UUID: Date]) -> [UUID: Int] {
        let all = cells.flatMap(\.photoIDs)
        let timed = all.filter { times[$0] != nil }.sorted { (times[$0]!, $0.uuidString) < (times[$1]!, $1.uuidString) }
        let untimed = all.filter { times[$0] == nil }
        return Dictionary((timed + untimed).enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    /// Changes which block holds which photos, then lays the record out again in capture order: each
    /// block of photos where its first photo is, and every memo in front of the photo it stood before.
    /// `emptiesBlocks`: an edit the owner made; laying the record out again when it opens or is saved
    /// rewrites none of its blocks.
    /// `anchoring`, given the capture order: memos (blocks without photos) to stand in front of another
    /// photo afterwards (at the end for nil).
    private mutating func applyRuns(times: [UUID: Date], emptiesBlocks: Bool = true,
                                    anchoring: ([UUID: Int]) -> [UUID: UUID?] = { _ in [:] },
                                    _ change: (inout [JournalCell], [UUID: Int]) throws -> Void) throws {
        let order = Self.captureOrder(cells, times: times)
        // Each block's photo: its own first photo, or for a block without photos the first photo after it.
        var anchors: [UUID: UUID] = [:], next: UUID?
        for cell in cells.reversed() {
            if let first = cell.photoIDs.min(by: { order[$0]! < order[$1]! }) { next = first }
            if let next { anchors[cell.id] = cell.photoIDs.isEmpty ? next : cell.photoIDs.min { order[$0]! < order[$1]! } }
        }
        let moved = anchoring(order)
        if !moved.isEmpty {
            let loose = Set(cells.lazy.filter(\.photoIDs.isEmpty).map(\.id))
            for (id, photo) in moved where loose.contains(id) { anchors[id] = photo }
        }
        var changed = cells
        try change(&changed, order)
        // Every run edit ends with no empty photo block: one this edit left without photos, or one of the
        // owner's already without them, becomes a memo when it holds writing and goes when it holds nothing.
        let hadPhotos = emptiesBlocks ? Set(cells.lazy.filter { !$0.photoIDs.isEmpty }.map(\.id)) : []
        if emptiesBlocks { changed = changed.compactMap { cell in
            guard cell.kind == .photoGroup, cell.photoIDs.isEmpty, !cell.isItineraryPhotos,
                  hadPhotos.contains(cell.id) || cell.origin == .human || cell.ownerRun == true else { return cell }
            return Self.emptied(cell)
        } }
        let untimed = Set(changed.flatMap(\.photoIDs).filter { times[$0] == nil })
        self = try Self(cells: Self.laidOut(changed, anchors: anchors, order: order, untimed: untimed))
    }

    /// The record in capture order. Blocks of photos split where another block's photo lies between two of
    /// theirs (an owner's block keeps its writing in its first part) and stand where their first photo is;
    /// a block without photos stands in front of its anchor photo, splitting an app block there. A photo
    /// without a time (`untimed`: one the day does not show) splits nothing and stays with its block's
    /// first part. A part split off keeps an id made from its block's and its first photo's, so the same
    /// record laid out twice (for the screen, then for an edit) gives the same blocks.
    static func laidOut(_ cells: [JournalCell], anchors: [UUID: UUID], order: [UUID: Int], untimed: Set<UUID> = []) -> [JournalCell] {
        var holder: [UUID: Int] = [:]
        for (index, cell) in cells.enumerated() { for id in cell.photoIDs { holder[id] = index } }
        // An app block left without photos goes, unless it holds references.
        let loose = cells.filter { $0.photoIDs.isEmpty && !($0.isItineraryPhotos && $0.knowledgeIDs.isEmpty && $0.visitIDs.isEmpty && $0.routeIDs.isEmpty) }
        let starts = Set(loose.compactMap { anchors[$0.id] }.filter { id in holder[id].map { cells[$0].isItineraryPhotos } ?? false })
        var pieces: [(first: Int, cell: JournalCell)] = []
        for (index, cell) in cells.enumerated() where !cell.photoIDs.isEmpty {
            let sorted = cell.photoIDs.filter { !untimed.contains($0) }.sorted { order[$0]! < order[$1]! }
            var parts: [[UUID]] = [], previous = -2
            for id in sorted {
                let at = order[id]!
                // Another block's photo lies between, or a memo stands in front of this photo of the app's block.
                if parts.isEmpty || at != previous + 1 || (cell.isItineraryPhotos && starts.contains(id) && holder[id] == index) { parts.append([id]) }
                else { parts[parts.count - 1].append(id) }
                previous = at
            }
            let loosePhotos = cell.photoIDs.filter(untimed.contains)
            if !loosePhotos.isEmpty { if parts.isEmpty { parts = [loosePhotos] } else { parts[0] += loosePhotos } }
            for (offset, part) in parts.enumerated() {
                var piece = offset == 0 ? cell : JournalCell(id: pieceID(cell.id, part[0]), kind: .photoGroup, title: cell.isItineraryPhotos ? cell.title : "",
                    origin: cell.isItineraryPhotos ? .sourceDraft : .human)
                if offset > 0, !cell.isItineraryPhotos { piece.ownerRun = true }
                piece.photoIDs = part
                // Every part of an owner's block is shown on the map as the block was.
                if !cell.isItineraryPhotos { piece.mapPlacement = placement(cell.mapPlacement, for: part) }
                piece.coverPhotoID = cell.coverPhotoID.flatMap { part.contains($0) ? $0 : nil } ?? part.first
                pieces.append((order[part[0]]!, piece))
            }
        }
        pieces.sort { $0.first < $1.first }
        var before: [Int: [JournalCell]] = [:], end: [JournalCell] = []
        let pieceOf: [UUID: Int] = Dictionary(pieces.enumerated().flatMap { index, piece in piece.cell.photoIDs.map { ($0, index) } },
                                              uniquingKeysWith: { first, _ in first })
        for cell in loose {
            if let anchor = anchors[cell.id], let index = pieceOf[anchor] { before[index, default: []].append(cell) } else { end.append(cell) }
        }
        var result: [JournalCell] = []
        for (index, piece) in pieces.enumerated() { result += before[index] ?? []; result.append(piece.cell) }
        return result + end
    }

    /// The id of the part of block `cell` that starts at `photo`: the same each time it is split off there.
    static func pieceID(_ cell: UUID, _ photo: UUID) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        withUnsafeBytes(of: cell.uuid) { a in withUnsafeBytes(of: photo.uuid) { b in for i in 0..<16 { bytes[i] = a[i] ^ b[i] } } }
        bytes[6] = (bytes[6] & 0x0F) | 0x40; bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
    /// `lower...upper` of the capture order, refused (never trapped) when an edit's ends come apart.
    private static func span(_ lower: Int?, _ upper: Int?) throws -> ClosedRange<Int> {
        guard let lower, let upper, lower <= upper else { throw runError(String(localized: "사진 순서가 바뀌었습니다. 다시 해 보세요.")) }
        return lower...upper
    }

    /// Takes `ids` out of whatever blocks hold them.
    private static func take(_ ids: Set<UUID>, from cells: inout [JournalCell]) {
        for index in cells.indices where !ids.isDisjoint(with: cells[index].photoIDs) {
            cells[index].photoIDs.removeAll { ids.contains($0) }
            if let cover = cells[index].coverPhotoID, !cells[index].photoIDs.contains(cover) { cells[index].coverPhotoID = cells[index].photoIDs.first }
            if !cells[index].isItineraryPhotos { cells[index].origin = .human }
        }
    }

    /// What a part of a block keeps of the block's map placement: photos spread stay spread, and photos
    /// gathered at one photo's place stay so only in the part that holds that photo (else the app decides).
    static func placement(_ placement: JournalCell.MapPlacement?, for part: [UUID]) -> JournalCell.MapPlacement? {
        if case .at(let photo)? = placement, !part.contains(photo) { return nil }
        return placement
    }

    /// A new block of the owner's. It has no title of its own, so it is never taken for one the app named.
    private static func ownerBlock(_ ids: [UUID]) -> JournalCell {
        var cell = JournalCell(kind: .photoGroup, title: "", photoIDs: ids, coverPhotoID: ids.first, origin: .human)
        cell.ownerRun = true
        return cell
    }

    /// Puts every photo of the record in `range` of the capture order into the owner's block `target`
    /// (a new one when nil). Photos of another block of the owner's (other than `source`) are not taken:
    /// the edits that call this never reach into one.
    private static func assign(_ range: ClosedRange<Int>, to target: UUID?, in cells: inout [JournalCell], order: [UUID: Int], from source: UUID? = nil) throws {
        let others = Set(cells.filter { JournalPhotoRuns.isRun($0) && $0.id != target && $0.id != source }.flatMap(\.photoIDs))
        let ids = cells.flatMap(\.photoIDs).filter { order[$0].map(range.contains) == true && !others.contains($0) }
        guard !ids.isEmpty else { throw runError(String(localized: "묶음에 넣을 사진이 없습니다.")) }
        let sourceCell = source.flatMap { id in cells.first { $0.id == id } }
        let cover = target.flatMap { id in cells.first { $0.id == id }?.coverPhotoID }
        take(Set(ids), from: &cells)
        if let target, let index = cells.firstIndex(where: { $0.id == target }) {
            cells[index].photoIDs += ids
            cells[index].origin = .human; cells[index].ownerRun = true
            cells[index].coverPhotoID = cover.flatMap { cells[index].photoIDs.contains($0) ? $0 : nil } ?? cells[index].photoIDs.first
        } else { cells.append(ownerBlock(ids)) }
        if let sourceCell, let index = cells.firstIndex(where: { $0.id == sourceCell.id }), cells[index].photoIDs.isEmpty { dissolve(at: index, in: &cells) }
    }

    /// The owner's block `cellID` goes into `target`: its photos, references, title and text, joined as a
    /// merge of the next block does.
    private static func absorb(_ cellID: UUID, into target: UUID, in cells: inout [JournalCell]) throws {
        guard let from = cells.firstIndex(where: { $0.id == cellID }), cells.contains(where: { $0.id == target }) else { throw runError(String(localized: "합칠 사진 묶음을 찾을 수 없습니다.")) }
        let second = cells.remove(at: from)
        let into = cells.firstIndex { $0.id == target }!
        cells[into].text = [cells[into].text, second.title, second.text].filter { !$0.isEmpty }.joined(separator: "\n\n")
        cells[into].photoIDs += second.photoIDs
        cells[into].knowledgeIDs = unique(cells[into].knowledgeIDs + second.knowledgeIDs)
        cells[into].visitIDs = unique(cells[into].visitIDs + second.visitIDs)
        cells[into].routeIDs = unique(cells[into].routeIDs + second.routeIDs)
        cells[into].origin = .human; cells[into].ownerRun = true
    }

    /// Gives photos back to the app's groups, which show them at their own time; an owner's block left
    /// without photos goes, or stays as a memo when it holds writing.
    private static func release(_ ids: [UUID], from cells: inout [JournalCell], order: [UUID: Int]) {
        guard let lowest = ids.compactMap({ order[$0] }).min() else { return }
        let owners = cells.indices.filter { JournalPhotoRuns.isRun(cells[$0]) && !Set(ids).isDisjoint(with: cells[$0].photoIDs) }.map { cells[$0].id }
        take(Set(ids), from: &cells)
        let app = cells.indices.filter { cells[$0].isItineraryPhotos }
        let nearest = app.flatMap { index in cells[index].photoIDs.compactMap { order[$0] }.map { (index, $0) } }
        let host = nearest.filter { $0.1 < lowest }.max { $0.1 < $1.1 }?.0 ?? nearest.min { $0.1 < $1.1 }?.0
        if let host { cells[host].photoIDs += ids }
        else { cells.append(JournalCell(kind: .photoGroup, title: "사진", photoIDs: ids, coverPhotoID: ids.first, origin: .sourceDraft)) }
        for id in owners { if let index = cells.firstIndex(where: { $0.id == id }), cells[index].photoIDs.isEmpty { dissolve(at: index, in: &cells) } }
    }

    /// An owner's block left without photos: with writing or references it stays as a memo that holds
    /// them, and with neither it goes.
    private static func dissolve(at index: Int, in cells: inout [JournalCell]) {
        if let kept = emptied(cells[index]) { cells[index] = kept } else { cells.remove(at: index) }
    }
    /// What becomes of an owner's block left without photos: nil when it goes. A photo block that stays
    /// is a memo, never an empty photo block, which the itinerary would not show.
    static func emptied(_ cell: JournalCell) -> JournalCell? {
        var cell = cell
        let words = !cell.text.isEmpty || !cell.title.isEmpty
        let references = !cell.knowledgeIDs.isEmpty || !cell.visitIDs.isEmpty || !cell.routeIDs.isEmpty
        cell.coverPhotoID = nil
        if !words && !references && cell.chapterReviewID == nil && cell.liveMemoSource == nil { return nil }
        if cell.kind == .photoGroup { cell.kind = .note; cell.ownerRun = nil }
        return cell
    }

    /// The photos must be the record's own: a photo moved here from another day is kept by that day.
    private func requireRecord(_ ids: [UUID]) throws {
        let held = Set(photoIDs)
        guard ids.allSatisfy(held.contains) else { throw Self.runError(String(localized: "다른 날에 찍은 사진은 이날 묶음에 넣을 수 없습니다.")) }
    }
    static func runError(_ reason: String) -> JournalError { .invalid(reason) }
    private static func unique(_ ids: [UUID]) -> [UUID] { var seen = Set<UUID>(); return ids.filter { seen.insert($0).inserted } }
}
