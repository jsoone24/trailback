import Foundation

// Fast reader for a journal revision row (`JournalRevision`): a day's record keeps its photo ids, its editorial
// cells and the 400 or so photo moments of the trip's source snapshot, and the library keeps every revision of it.
// What it does not cover (a cell with a live memo or a map placement, the knowledge and visit sources, the AI
// references, the travel scope) is decoded by `JSONDecoder` from the bytes of that one value.

extension RowScanner {
    mutating func timeZoneTransition() -> TripTimeZoneTransition? {
        var time: Date?, from: String?, to: String?, ids: [UUID]?, method: String?
        guard object({ key, scanner in
            if key.isKey("time") { guard time == nil else { return false }; time = scanner.date(); return time != nil }
            if key.isKey("fromTimeZoneID") { guard from == nil else { return false }; from = scanner.string(); return from != nil }
            if key.isKey("toTimeZoneID") { guard to == nil else { return false }; to = scanner.string(); return to != nil }
            if key.isKey("observationIDs") { guard ids == nil else { return false }; ids = scanner.array { $0.uuid() }; return ids != nil }
            if key.isKey("method") { guard method == nil else { return false }; method = scanner.string(); return method != nil }
            return scanner.skip()
        }), let time, let from, let to, let ids, let method else { return nil }
        return TripTimeZoneTransition(time: time, fromTimeZoneID: from, toTimeZoneID: to, observationIDs: ids, method: method)
    }
    /// A day's frozen collection scope (an interval is its start and duration, as `DateInterval` writes it).
    mutating func journalTravelScope() -> JournalTravelDayScope? {
        var interval: DateInterval?, local: String?, zone: String?, transitions: [TripTimeZoneTransition]?
        guard object({ key, scanner in
            if key.isKey("interval") {
                guard interval == nil else { return false }
                var start: Date?, duration: Double?
                guard scanner.object({ key, inner in
                    if key.isKey("start") { guard start == nil else { return false }; start = inner.date(); return start != nil }
                    if key.isKey("duration") { guard duration == nil else { return false }; duration = inner.double(); return duration != nil }
                    return inner.skip()
                }), let start, let duration, duration >= 0 else { return false }
                interval = DateInterval(start: start, duration: duration); return true
            }
            if key.isKey("localDate") { guard local == nil else { return false }; local = scanner.string(); return local != nil }
            if key.isKey("initialTimeZoneID") { guard zone == nil else { return false }; zone = scanner.string(); return zone != nil }
            if key.isKey("transitions") {
                guard transitions == nil else { return false }
                transitions = scanner.array { $0.element(TripTimeZoneTransition.self) { $0.timeZoneTransition() } }; return transitions != nil
            }
            return scanner.skip()
        }), let interval, let local, let zone, let transitions else { return nil }
        return JournalTravelDayScope(interval: interval, localDate: local, initialTimeZoneID: zone, transitions: transitions)
    }
    mutating func journalCell() -> JournalCell? {
        var id: UUID?, kind: JournalCell.Kind?, title: String?, text: String?, photoIDs: [UUID]?, cover: UUID??
        var knowledge: [UUID]?, visits: [UUID]?, routes: [UUID]?, origin: JournalCell.Origin?, chapter: UUID??, ownerRun: Bool??
        guard object({ key, scanner in
            if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
            if key.isKey("kind") { guard kind == nil else { return false }; kind = scanner.rawEnum(JournalCell.Kind.self); return kind != nil }
            if key.isKey("title") { guard title == nil else { return false }; title = scanner.string(); return title != nil }
            if key.isKey("text") { guard text == nil else { return false }; text = scanner.string(); return text != nil }
            if key.isKey("photoIDs") { guard photoIDs == nil else { return false }; photoIDs = scanner.array { $0.uuid() }; return photoIDs != nil }
            if key.isKey("coverPhotoID") { guard cover == nil else { return false }; cover = scanner.optional { $0.uuid() }; return cover != nil }
            if key.isKey("knowledgeIDs") { guard knowledge == nil else { return false }; knowledge = scanner.array { $0.uuid() }; return knowledge != nil }
            if key.isKey("visitIDs") { guard visits == nil else { return false }; visits = scanner.array { $0.uuid() }; return visits != nil }
            if key.isKey("routeIDs") { guard routes == nil else { return false }; routes = scanner.array { $0.uuid() }; return routes != nil }
            if key.isKey("origin") { guard origin == nil else { return false }; origin = scanner.rawEnum(JournalCell.Origin.self); return origin != nil }
            if key.isKey("chapterReviewID") { guard chapter == nil else { return false }; chapter = scanner.optional { $0.uuid() }; return chapter != nil }
            if key.isKey("ownerRun") { guard ownerRun == nil else { return false }; ownerRun = scanner.optional { $0.bool() }; return ownerRun != nil }
            // A live memo or a map placement is read by `JSONDecoder`.
            if key.isKey("liveMemoSource") || key.isKey("mapPlacement") { return scanner.null() }
            return scanner.skip()
        }), let id, let kind, let title, let text, let photoIDs, let knowledge, let visits, let routes, let origin else { return nil }
        var cell = JournalCell(id: id, kind: kind, title: title, text: text, photoIDs: photoIDs, coverPhotoID: cover ?? nil,
                               knowledgeIDs: knowledge, visitIDs: visits, routeIDs: routes, origin: origin, chapterReviewID: chapter ?? nil)
        cell.ownerRun = ownerRun ?? nil
        return cell
    }
    mutating func journalSources() -> JournalSources? {
        var version: String?, trip: UUID?, title: String?, photos: [TripPhotoMoment]?
        var knowledge: [JournalKnowledgeSource]?, visits: [JournalVisitSource]?, routes: [JournalRouteSource]??, scope: JournalTravelDayScope??
        guard object({ key, scanner in
            if key.isKey("version") { guard version == nil else { return false }; version = scanner.string(); return version != nil }
            if key.isKey("tripRevisionID") { guard trip == nil else { return false }; trip = scanner.uuid(); return trip != nil }
            if key.isKey("tripTitle") { guard title == nil else { return false }; title = scanner.string(); return title != nil }
            if key.isKey("photos") {
                guard photos == nil else { return false }
                photos = scanner.array { $0.element(TripPhotoMoment.self) { $0.tripPhotoMoment() } }; return photos != nil
            }
            if key.isKey("knowledge") { guard knowledge == nil else { return false }; knowledge = scanner.decoded([JournalKnowledgeSource].self); return knowledge != nil }
            if key.isKey("visits") { guard visits == nil else { return false }; visits = scanner.decoded([JournalVisitSource].self); return visits != nil }
            if key.isKey("routes") { guard routes == nil else { return false }; routes = scanner.optional { $0.decoded([JournalRouteSource].self) }; return routes != nil }
            if key.isKey("travelScope") { guard scope == nil else { return false }; scope = scanner.optional { $0.element(JournalTravelDayScope.self) { $0.journalTravelScope() } }; return scope != nil }
            return scanner.skip()
        }), let version, let trip, let title, let photos, let knowledge, let visits else { return nil }
        return JournalSources(version: version, tripRevisionID: trip, tripTitle: title, photos: photos, knowledge: knowledge, visits: visits,
                              routes: routes ?? nil, travelScope: scope ?? nil)
    }
}

extension JournalRevision: FastRowDecodable {
    static func fastDecode(_ row: Data) -> Self? {
        row.withUnsafeBytes { raw in
            var scanner = RowScanner(raw)
            var id: UUID?, journalID: UUID?, title: String?, narrative: String?, photoIDs: [UUID]?, knowledge: [UUID]?, visits: [UUID]?
            var routes: [UUID]??, sources: JournalSources?, signature: String??, references: [JournalAIReference]??, cells: [JournalCell]??
            var chapters: [JournalChapterAIReference]??, origin: Origin?, createdAt: Date?, supersedes: UUID??, restored: UUID??
            guard scanner.object({ key, scanner in
                if key.isKey("id") { guard id == nil else { return false }; id = scanner.uuid(); return id != nil }
                if key.isKey("journalID") { guard journalID == nil else { return false }; journalID = scanner.uuid(); return journalID != nil }
                if key.isKey("title") { guard title == nil else { return false }; title = scanner.string(); return title != nil }
                if key.isKey("narrative") { guard narrative == nil else { return false }; narrative = scanner.string(); return narrative != nil }
                if key.isKey("photoIDs") { guard photoIDs == nil else { return false }; photoIDs = scanner.array { $0.uuid() }; return photoIDs != nil }
                if key.isKey("knowledgeIDs") { guard knowledge == nil else { return false }; knowledge = scanner.array { $0.uuid() }; return knowledge != nil }
                if key.isKey("visitIDs") { guard visits == nil else { return false }; visits = scanner.array { $0.uuid() }; return visits != nil }
                if key.isKey("routeIDs") { guard routes == nil else { return false }; routes = scanner.optional { $0.array { $0.uuid() } }; return routes != nil }
                if key.isKey("sources") { guard sources == nil else { return false }; sources = scanner.element(JournalSources.self) { $0.journalSources() }; return sources != nil }
                if key.isKey("sourceSignature") { guard signature == nil else { return false }; signature = scanner.optionalString(); return signature != nil }
                if key.isKey("aiReferences") { guard references == nil else { return false }; references = scanner.optional { $0.decoded([JournalAIReference].self) }; return references != nil }
                if key.isKey("cells") {
                    guard cells == nil else { return false }
                    cells = scanner.optional { $0.array { $0.element(JournalCell.self) { $0.journalCell() } } }; return cells != nil
                }
                if key.isKey("chapterReferences") { guard chapters == nil else { return false }; chapters = scanner.optional { $0.decoded([JournalChapterAIReference].self) }; return chapters != nil }
                if key.isKey("origin") { guard origin == nil else { return false }; origin = scanner.rawEnum(Origin.self); return origin != nil }
                if key.isKey("createdAt") { guard createdAt == nil else { return false }; createdAt = scanner.date(); return createdAt != nil }
                if key.isKey("supersedesID") { guard supersedes == nil else { return false }; supersedes = scanner.optional { $0.uuid() }; return supersedes != nil }
                if key.isKey("restoredFromID") { guard restored == nil else { return false }; restored = scanner.optional { $0.uuid() }; return restored != nil }
                return scanner.skip()
            }), scanner.atEnd(), let id, let journalID, let title, let narrative, let photoIDs, let knowledge, let visits, let sources, let origin, let createdAt else { return nil }
            return JournalRevision(id: id, journalID: journalID, title: title, narrative: narrative, photoIDs: photoIDs, knowledgeIDs: knowledge, visitIDs: visits,
                routeIDs: routes ?? nil, sources: sources, sourceSignature: signature ?? nil, aiReferences: references ?? nil, cells: cells ?? nil,
                chapterReferences: chapters ?? nil, origin: origin, createdAt: createdAt, supersedesID: supersedes ?? nil, restoredFromID: restored ?? nil)
        }
    }
}
