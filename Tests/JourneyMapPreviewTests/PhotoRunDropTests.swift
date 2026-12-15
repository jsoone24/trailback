import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// The rows and hops around the day's photo runs. Synthetic only.
struct PhotoRunDropTests {
    private let start = Date(timeIntervalSince1970: 1_781_395_200) // 2026-06-14 00:00 UTC
    private func at(_ hour: Double) -> Date { start.addingTimeInterval(hour * 3_600) }

    @Test func rowsFollowTheRunsEvenWhenTwoStartInTheSameSecond() {
        let p = UUID(), q = UUID(), r = UUID()
        // An owner's block of one burst photo, then the app's piece holding the other, same second.
        let runs: [JournalPhotoRuns.Run] = [.owner(cellID: UUID(), photoIDs: [p]), .app(photoIDs: [q], groupIndex: 0), .app(photoIDs: [r], groupIndex: 0)]
        #expect(RecallDayRuns.index([p, nil, q, r], runs: runs) == [0: 0, 2: 1, 3: 2])
        #expect(RecallDayRuns.index([q, p], runs: runs) == [0: 1, 1: 0])
        // Pieces keep their order; a time zone change goes before the first piece at or after it.
        let pieces: [(String, Date)] = [("own", at(1)), ("app", at(1)), ("late", at(3))]
        let zones: [(String, Date)] = [("zone1", at(1)), ("zone2", at(2)), ("zone9", at(9))]
        let rows = RecallDayRuns.interleave(pieces, zones: zones, start: \.1).map(\.0)
        #expect(rows == ["zone1", "own", "app", "zone2", "late", "zone9"])
    }

    @Test func hopsStandBetweenThePiecesOfACutGroupAndInsideABlockThatTookInSeveral() {
        struct Hop { let id: String; let start: Date; let end: Date }
        let day = DateInterval(start: start, duration: 86_400)
        // A group from 9 to 12 cut by the owner's block from 10 to 11: before, block and after are three
        // rows; a hop between the block and the part after it stands in front of that part.
        let cut = [(index: 0, start: at(9), end: at(9.9)), (index: 1, start: at(10), end: at(10.5)), (index: 2, start: at(11), end: at(12))]
        let between = Hop(id: "between", start: at(10.55), end: at(10.95))
        let placed = RecallHopPlacement.place([between], groups: cut, day: day, spans: [1], id: \.id, start: \.start, end: \.end)
        #expect(placed.before[2]?.from == 1 && placed.before[2]?.hops.map(\.id) == ["between"])
        // A block that took in two groups and the hop made between them: the hop comes right after it.
        let merged = [(index: 0, start: at(9), end: at(12)), (index: 1, start: at(14), end: at(15))]
        let inside = Hop(id: "inside", start: at(10), end: at(10.5)), later = Hop(id: "later", start: at(12.5), end: at(13.5))
        let spans = RecallHopPlacement.place([inside, later], groups: merged, day: day, spans: [0], id: \.id, start: \.start, end: \.end)
        #expect(spans.before[1]?.from == 0 && spans.before[1]?.hops.map(\.id) == ["inside", "later"])
        // The app's own group keeps a hop inside it out, as before.
        let plain = RecallHopPlacement.place([inside, later], groups: merged, day: day, id: \.id, start: \.start, end: \.end)
        #expect(plain.all.map(\.id) == ["later"])
        // The day's last block shows a hop made inside it after it.
        let last = RecallHopPlacement.place([inside], groups: [(index: 0, start: at(9), end: at(12))], day: day, spans: [0],
            id: \.id, start: \.start, end: \.end)
        #expect(last.after?.hops.map(\.id) == ["inside"] && last.after?.from == 0)
    }

    @Test func aHopThatSpansAGroupItsPositionsPassedByStandsInFrontOfTheGroupItReaches() {
        struct Hop { let id: String; let start: Date; let end: Date }
        let day = DateInterval(start: start, duration: 86_400)
        // 18:38 to 22:34 in one move whose positions skipped the photo at 19:47: no adjacent pair holds it.
        let groups = [(index: 0, start: at(18.6), end: at(18.7)), (index: 1, start: at(19.78), end: at(19.8)), (index: 2, start: at(22.55), end: at(23))]
        let across = Hop(id: "across", start: at(18.6), end: at(22.55)), inside = Hop(id: "inside", start: at(22.6), end: at(22.8))
        let placed = RecallHopPlacement.place([across, inside], groups: groups, day: day, id: \.id, start: \.start, end: \.end)
        #expect(placed.before[2]?.hops.map(\.id) == ["across"] && placed.before[2]?.from == 0)
        // A hop made inside one group stays out, with or without a hop spanning the day.
        #expect(placed.all.map(\.id) == ["across"])
    }

    @Test func aHopThatPassedOverGroupsLeavesItsOwnGroupInTheRunItJoins() {
        struct Hop { let id: String; let start: Date; let end: Date }
        let day = DateInterval(start: start, duration: 86_400)
        // An overnight bus from the group at 6, with two groups taken aboard, then a short taxi from the
        // last of those to the arrival: both stand in front of the arrival, each leaving its own group.
        let groups = [(index: 0, start: at(5.5), end: at(6)), (index: 1, start: at(7), end: at(7.5)), (index: 2, start: at(8), end: at(8.5)),
                      (index: 3, start: at(10), end: at(11))]
        let bus = Hop(id: "bus", start: at(6.05), end: at(9.6)), taxi = Hop(id: "taxi", start: at(9.5), end: at(9.95))
        let placed = RecallHopPlacement.place([bus, taxi], groups: groups, day: day, id: \.id, start: \.start, end: \.end)
        #expect(placed.before[3]?.hops.map(\.id) == ["bus", "taxi"] && placed.before[3]?.from == 2)
        #expect(placed.before[3]?.placed.map(\.from) == [0, 2])
        // A move to the next day that left before the last group leaves its own group, as one after it.
        let night = Hop(id: "night", start: at(9), end: at(30)), late = Hop(id: "late", start: at(11.1), end: at(28))
        let after = RecallHopPlacement.place([night, late], groups: groups, day: day, id: \.id, start: \.start, end: \.end)
        #expect(after.after?.hops.map(\.id) == ["night", "late"] && after.after?.from == 2 && after.after?.placed.map(\.from) == [2, 3])
    }

    @Test func aRoughReadingStandsOnTheLineOnlyWhenTheHopsAroundItAreFarLongerThanItsError() throws {
        let time = Date(timeIntervalSince1970: 1_668_550_400)
        func photo(_ minutes: Double, _ longitude: Double, _ accuracy: Double?) throws -> (RecallTripPoints.Photo, PhotoFixFusion.Fix) {
            let id = UUID(), place = try GeoCoordinate(latitude: 10.0, longitude: longitude), when = time.addingTimeInterval(minutes * 60)
            return (.init(id: id, time: when, coordinate: place, pinned: false, estimated: false, observed: true),
                    .init(id: id, time: when, coordinate: place, camera: "phone", accuracyMeters: accuracy))
        }
        // 1.5 km error between photos 100 km and 200 km away: it is on the way, so the line passes it.
        let far = [try photo(0, 20.0, 5), try photo(70, 21.02, 1_516), try photo(250, 22.75, 5)]
        let wide = RecallTripPoints.make(photos: far.map(\.0), fixes: far.map(\.1), stops: [], track: [])
        #expect(wide.count == 3)
        // The same error between photos 1 km apart is the route itself: it stays out.
        let near = [try photo(0, 20.0000, 5), try photo(1, 20.0039, 1_516), try photo(2, 20.0079, 5)]
        let short = RecallTripPoints.make(photos: near.map(\.0), fixes: near.map(\.1), stops: [], track: [])
        #expect(short.count == 2)
        // A reading beyond a few kilometres is a region, whatever the hops: it stays out.
        let region = [try photo(0, 20.0, 5), try photo(70, 21.02, 9_000), try photo(250, 22.75, 5)]
        #expect(RecallTripPoints.make(photos: region.map(\.0), fixes: region.map(\.1), stops: [], track: []).count == 2)
    }

    @Test func anOwnersBlockEmptiedWhileWrittenStaysOpenToTypeIn() {
        let block = JournalCell(kind: .photoGroup, title: "Lunch", photoIDs: [UUID()])
        var emptied = block; emptied.title = ""
        // Shown with its title; once it has been shown in this spell of writing, emptying it keeps it open.
        #expect(RecallDayTimelineView.showsRunText(block, writing: true, shownWhileWriting: []))
        #expect(RecallDayTimelineView.showsRunText(emptied, writing: true, shownWhileWriting: [block.id]))
        // A block given no words is photos only, written or read.
        #expect(!RecallDayTimelineView.showsRunText(emptied, writing: true, shownWhileWriting: []))
        #expect(!RecallDayTimelineView.showsRunText(emptied, writing: false, shownWhileWriting: [block.id]))
    }
}
