import Foundation
import Testing
import JourneyCore
@testable import Journey

/// Which rows of a day's itinerary make one 장소 or 경로 block, and where photos let go on a block land.
/// Synthetic times and places only.
@Suite struct RecallItineraryBlocksTests {
    private typealias Groups = RecallItineraryGroups
    private typealias Blocks = RecallItineraryBlocks
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private func at(_ hour: Double) -> Date { Self.start.addingTimeInterval(hour * 3_600) }
    private func photos(_ from: Double, _ to: Double, place: String? = nil, heading: Bool = false, zone: Bool = false) -> Groups.Row {
        Groups.Row(start: at(from), end: at(to), isPhotos: !zone, isZoneChange: zone, place: place, heading: heading)
    }
    private func table(_ rows: [Groups.Row], hops: [Groups.Hop], counts: [Int]) -> Blocks.Table {
        let layout = Groups.layout(rows: rows, hops: hops)
        return Blocks.table(groups: layout, rows: zip(rows, counts).map { Blocks.Row(start: $0.start, end: $0.end, photos: $1) })
    }

    @Test func aPlaceChapterIsOneBlockWithItsSpanAndCount() {
        // An airport's photos in two groups, then a move's photos, then the next place.
        let rows = [photos(6.2, 6.5, place: "a", heading: true), photos(6.6, 6.9, place: "a"), photos(8, 18), photos(19.3, 19.3, place: "b", heading: true)]
        let table = table(rows, hops: [Groups.Hop(key: "drive", start: at(7), end: at(19.2), before: 3, from: 1)], counts: [4, 5, 254, 1])
        #expect(table.blocks.map(\.kind) == [.place, .move, .place])
        let airport = table.blocks[0]
        #expect(airport.rows == 0...1 && airport.start == at(6.2) && airport.end == at(6.9) && airport.photos == 9)
        #expect(table.opens(0) && !table.closes(0) && table.closes(1))
    }

    @Test func aMoveHoldsThePhotosTakenDuringIt() {
        let rows = [photos(6, 7, place: "a", heading: true), photos(8, 18), photos(19.3, 19.3, place: "b", heading: true)]
        let table = table(rows, hops: [Groups.Hop(key: "drive", start: at(7), end: at(19.2), before: 2, from: 0)], counts: [9, 254, 1])
        let move = table.block(of: 1)
        #expect(move?.head == .move(hop: "drive") && move?.rows == 1...1 && move?.photos == 254)
        #expect(table.opens(1) && table.closes(1))
    }

    @Test func aRunOfFlightsIsOneMoveBlockAcrossAZoneChange() {
        // Two flights that meet, photos aboard each, a time zone change between them.
        let reach = DateInterval(start: at(9), end: at(16))
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(12, 12, zone: true), photos(13, 14), photos(17, 18, place: "b", heading: true)]
        let hops = [Groups.Hop(key: "first", start: at(9), end: at(11.5), before: 3, from: 0, reach: reach, leads: true),
                    Groups.Hop(key: "second", start: at(12.5), end: at(16), before: 4, from: 3, reach: reach)]
        let table = table(rows, hops: hops, counts: [3, 4, 0, 6, 2])
        let run = table.block(of: 1)
        #expect(run?.kind == .move && run?.rows == 1...3 && run?.photos == 10)
        #expect(table.block(of: 2) == run)
        #expect(table.block(of: 4)?.kind == .place)
    }

    @Test func loosePhotosAreInNoBlock() {
        // Photos with no place, no move around them.
        let rows = [photos(8, 9), photos(10, 11, place: "a", heading: true)]
        let table = table(rows, hops: [], counts: [3, 2])
        #expect(table.block(of: 0) == nil && !table.holdsFront(of: 0))
        #expect(table.block(of: 1)?.kind == .place)
    }

    @Test func blocksAreInTimeOrder() {
        let rows = [photos(6, 7, place: "a", heading: true), photos(8, 9), photos(10, 11, place: "b", heading: true), photos(11.5, 12, place: "b")]
        let table = table(rows, hops: [Groups.Hop(key: "walk", start: at(7.5), end: at(9.5), before: 2, from: 0)], counts: [1, 1, 1, 1])
        #expect(table.blocks.map(\.rows.lowerBound) == [0, 1, 2])
        #expect(zip(table.blocks, table.blocks.dropFirst()).allSatisfy { $0.start < $1.start })
    }

    @Test func aNoteInFrontOfALaterRowIsInsideTheBlock() {
        // What stands in front of a place's later group (a memo, the gap's line) is inside the place; in
        // front of its heading, between blocks; in front of a move's first photos, under its line.
        let rows = [photos(6, 7, place: "a", heading: true), photos(7.5, 8, place: "a"), photos(9, 10), photos(11, 12, place: "b", heading: true)]
        let table = table(rows, hops: [Groups.Hop(key: "drive", start: at(8.5), end: at(10.8), before: 3, from: 1)], counts: [2, 2, 2, 2])
        #expect(!table.holdsFront(of: 0))
        #expect(table.holdsFront(of: 1))
        #expect(table.block(of: 2)?.kind == .move && table.holdsFront(of: 2))
        #expect(!table.holdsFront(of: 3))
    }

    @Test func photosLetGoOnABlockLandInFrontOfItsLastPhoto() {
        let a = UUID(), b = UUID(), c = UUID(), next = UUID(), dragged = UUID()
        let day = [a, b, c, next, dragged]
        let landing = Blocks.landing(blockPhotos: [a, b, c], dayOrder: day, moving: [dragged])
        #expect(landing?.before == b && landing?.after == c)
        // One photo of the block stays: after it, before the day's next photo that stays.
        let one = Blocks.landing(blockPhotos: [a, b], dayOrder: day, moving: [b, dragged])
        #expect(one?.before == a && one?.after == c)
        // At the day's end.
        let end = Blocks.landing(blockPhotos: [next], dayOrder: day, moving: [dragged])
        #expect(end?.before == next && end?.after == nil)
    }

    @Test func photosLetGoOnTheirOwnBlockChangeNothing() {
        let a = UUID(), b = UUID()
        #expect(Blocks.landing(blockPhotos: [a, b], dayOrder: [a, b], moving: [b]) == nil)
    }
}

extension RecallItineraryBlocksTests {
    @Test func onlyAStopAtTheBlocksVeryStartNamesIt() {
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        #expect(RecallItineraryBlocks.namesBlock(stopAt: start, blockStart: start))
        #expect(!RecallItineraryBlocks.namesBlock(stopAt: start.addingTimeInterval(-60), blockStart: start))
    }
    @Test func aBlocksOwnPhotosGiveItsStripsGap() {
        let a = UUID(), b = UUID(), next = UUID()
        #expect(RecallItineraryBlocks.lastGap(of: [a, b], dayOrder: [a, b, next])! == (a, b))
        #expect(RecallItineraryBlocks.lastGap(of: [b], dayOrder: [a, b, next])! == (b, next))
        #expect(RecallItineraryBlocks.lastGap(of: [], dayOrder: [a]) == nil)
    }
}

extension RecallItineraryBlocksTests {
    @Test func photosLetGoOnABlockLandWhereThereIsRoomForThem() {
        let a = UUID(), b = UUID(), c = UUID(), next = UUID(), dragged = [UUID(), UUID()]
        let base = Date(timeIntervalSince1970: 1_781_395_200)
        // The last two photos a second apart: no room for two between them, so in front of the one before.
        let times = [a: base, b: base.addingTimeInterval(600), c: base.addingTimeInterval(601), next: base.addingTimeInterval(1_200)]
        let landing = RecallItineraryBlocks.landing(blockPhotos: [a, b, c], dayOrder: [a, b, c, next] + dragged, moving: dragged, times: times)
        #expect(landing?.before == a && landing?.after == b)
        // No room inside at all: after the block's last photo.
        let tight = [a: base, b: base.addingTimeInterval(1), c: base.addingTimeInterval(2), next: base.addingTimeInterval(1_200)]
        let after = RecallItineraryBlocks.landing(blockPhotos: [a, b, c], dayOrder: [a, b, c, next] + dragged, moving: dragged, times: tight)
        #expect(after?.before == c && after?.after == next)
    }
}

extension RecallItineraryBlocksTests {
    @Test func photosPutAfterABlocksLastPhotoTakeATimeRightAfterIt() throws {
        // 'Hotel' has one photo at 10:00; the move out leaves at 10:30; the next place's photo is at 13:00.
        let base = Date(timeIntervalSince1970: 1_781_395_200)
        let hotel = UUID(), museum = UUID(), dragged = UUID()
        let times = [hotel: base, museum: base.addingTimeInterval(3 * 3_600)]
        let spot = try #require(RecallItineraryBlocks.lastGap(of: [hotel], dayOrder: [hotel, museum, dragged], skipping: [dragged], times: times))
        #expect(spot == (hotel, museum))
        let end = try #require(RecallItineraryBlocks.afterBound(last: base, next: times[museum], departs: base.addingTimeInterval(1_800), count: 1))
        let landed = EditSlot.slotTimes(before: base, after: end, count: 1)
        // A minute after the hotel's photo: before the move leaves, far from the museum.
        #expect(landed == [base.addingTimeInterval(60)])
        // A move leaving the very second of the last photo: the photos stay seconds after it.
        #expect(RecallItineraryBlocks.afterBound(last: base, next: times[museum], departs: base, count: 2) == base.addingTimeInterval(3))
        // The next photo sooner than the step: never past it.
        #expect(RecallItineraryBlocks.afterBound(last: base, next: base.addingTimeInterval(30), departs: nil, count: 1) == base.addingTimeInterval(30))
        // At the day's end, with no move after it: the edge step after it.
        #expect(RecallItineraryBlocks.afterBound(last: base, next: nil, departs: nil, count: 1) == nil)
    }
    @Test func photosPutOnAMoveWithNoPhotoTakeATimeDuringIt() {
        let base = Date(timeIntervalSince1970: 1_781_395_200)
        let a = UUID(), b = UUID(), dragged = UUID()
        let times = [a: base, b: base.addingTimeInterval(4 * 3_600), dragged: base.addingTimeInterval(60)]
        let walk = DateInterval(start: base.addingTimeInterval(3_600), end: base.addingTimeInterval(5_400))
        // The dragged photo itself is left out of the photos either side.
        let spot = RecallItineraryBlocks.spanGap(walk, dayOrder: [a, dragged, b], times: times, skipping: [dragged])
        #expect(spot.before == a && spot.after == b)
        let bounds = RecallItineraryBlocks.within(walk, before: times[a], after: times[b], count: 1)
        #expect(bounds.start == walk.start && bounds.end == walk.end)
        // A move too short for them: the photos either side as they are.
        let blink = DateInterval(start: walk.start, duration: 0)
        let wide = RecallItineraryBlocks.within(blink, before: times[a], after: times[b], count: 1)
        #expect(wide.start == times[a] && wide.end == times[b])
    }
}
