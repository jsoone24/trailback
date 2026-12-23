#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import Journey

/// A line clicked on the map opens its row in the itinerary at once: the row it chooses, when a rebuilt
/// list answers again, and when a row under the pinned header still needs the jump. Synthetic values only.
@Suite struct RecallItineraryRevealTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private func at(_ hour: Double) -> Date { Self.start.addingTimeInterval(hour * 3_600) }

    @Test func aClickedMoveOpensTheHopItsTimeCoversMost() {
        let move = UUID(), other = UUID(), place = UUID()
        let hops = [RecallRevealTarget.Hop(key: "hop:a", movementID: move, start: at(9), end: at(10), before: "r2"),
                    RecallRevealTarget.Hop(key: "hop:b", movementID: move, start: at(11), end: at(13), before: "r3"),
                    RecallRevealTarget.Hop(key: "hop:c", movementID: other, start: at(14), end: at(15), before: nil)]
        let rows = [RecallRevealTarget.Row(id: "r1", start: at(8), end: at(9), sources: []),
                    RecallRevealTarget.Row(id: "r2", start: at(10.5), end: at(11), sources: [place]),
                    RecallRevealTarget.Row(id: "r3", start: at(13.5), end: at(14), sources: [])]
        // The line's time lies mostly in the second hop of the move.
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: move, span: DateInterval(start: at(9.5), end: at(12))) == "hop:b")
        // Without a time on this day, the move's first hop.
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: move, span: nil) == "hop:a")
        // A place opens the photo group it names.
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: place, span: nil) == "r2")
        // A line with neither: the hop it overlaps on its way to where it ends, else the group it ends in.
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: DateInterval(start: at(14.2), end: at(14.4))) == "hop:c")
        #expect(RecallRevealTarget.row(hops: [], rows: rows, movementID: nil, span: DateInterval(start: at(11), end: at(11.2))) == "r2")
        #expect(RecallRevealTarget.row(hops: [], rows: rows, movementID: nil, span: DateInterval(start: at(7), end: at(7.2))) == "r1")
        // Nothing to go by.
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: nil) == nil)
    }

    /// One move passes three photo groups and has one hop line, in front of the last. A piece between
    /// the first two groups opens the second group, where it arrives; the piece into the last group
    /// opens the hop line in front of it.
    @Test func aPieceOfAMoveOverSeveralGroupsOpensTheGroupItArrivesAt() {
        let move = UUID()
        let hops = [RecallRevealTarget.Hop(key: "hop:m", movementID: move, start: at(10), end: at(11.5), before: "r3")]
        let rows = [RecallRevealTarget.Row(id: "r1", start: at(9.5), end: at(10), sources: []),
                    RecallRevealTarget.Row(id: "r2", start: at(10.4), end: at(10.6), sources: []),
                    RecallRevealTarget.Row(id: "r3", start: at(11.5), end: at(12), sources: [])]
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: DateInterval(start: at(10), end: at(10.4))) == "r2")
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: DateInterval(start: at(10.6), end: at(11.5))) == "hop:m")
        // A row of no photos (a note) is not where hops arrive.
        let noted = [rows[0], RecallRevealTarget.Row(id: "note", start: at(10.1), end: at(10.5), sources: [], takesHops: false)] + rows.dropFirst()
        #expect(RecallRevealTarget.row(hops: hops, rows: noted, movementID: nil, span: DateInterval(start: at(10), end: at(10.4))) == "r2")
    }

    /// A move inside one photo group has no hop line of its own. The hops before and after it only touch
    /// it, and neither opens: the group it lies in does. A join of no length still opens the hop it is on.
    @Test func aMoveWithNoHopLineOpensTheGroupItLiesIn() {
        let inside = UUID(), next = UUID(), earlier = UUID()
        let hops = [RecallRevealTarget.Hop(key: "hop:earlier", movementID: earlier, start: at(9), end: at(10.05), before: "r1"),
                    RecallRevealTarget.Hop(key: "hop:next", movementID: next, start: at(11), end: at(11.5), before: "r2")]
        let rows = [RecallRevealTarget.Row(id: "r1", start: at(10), end: at(11), sources: []),
                    RecallRevealTarget.Row(id: "r2", start: at(11.5), end: at(12), sources: [])]
        let piece = DateInterval(start: at(10.1), end: at(11))
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: inside, span: piece) == "r1")
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: piece) == "r1")
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: DateInterval(start: at(9.5), end: at(9.5))) == "hop:earlier")
    }

    /// A piece drawn for a move that covers only part of it, inside one photo group, while the move's
    /// only hop line comes after that group: the piece's time opens the group, not the move's hop.
    @Test func aPieceOfAMoveOutsideItsHopOpensTheGroupItLiesIn() {
        let move = UUID()
        func clock(_ hour: Double, _ minute: Double, _ second: Double = 0) -> Date { at(hour + minute / 60 + second / 3_600) }
        let hops = [RecallRevealTarget.Hop(key: "hop:m", movementID: move, start: clock(11, 28, 18), end: clock(11, 40), before: "r2")]
        let rows = [RecallRevealTarget.Row(id: "r1", start: clock(11, 12, 54), end: clock(11, 28, 18), sources: []),
                    RecallRevealTarget.Row(id: "r2", start: clock(11, 40), end: clock(11, 50), sources: [])]
        let piece = DateInterval(start: clock(11, 14), end: clock(11, 28))
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: move, span: piece) == "r1")
        // A piece that shares the hop's time still opens the hop, and so does a click with no time here.
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: move, span: DateInterval(start: clock(11, 30), end: clock(11, 35))) == "hop:m")
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: move, span: nil) == "hop:m")
        // A group naming the move that holds the piece opens it.
        let named = [RecallRevealTarget.Row(id: "r0", start: clock(11, 0), end: clock(11, 12), sources: [move])] + rows
        #expect(RecallRevealTarget.row(hops: hops, rows: named, movementID: move, span: DateInterval(start: clock(11, 2), end: clock(11, 10))) == "r0")
    }

    /// Each kind of line the map draws asks with the time (and, if it was drawn for one, the move) of the
    /// piece under the pointer. Whatever the kind, a day with rows opens one of them: a line that jumps to
    /// nothing would be a failure.
    @Test func everyKindOfLineOpensARowOfItsDay() {
        let drive = UUID(), plane = UUID(), train = UUID()
        let hops = [RecallRevealTarget.Hop(key: "hop:drive", movementID: drive, start: at(10.75), end: at(11.6), before: "r2"),
                    RecallRevealTarget.Hop(key: "hop:plane", movementID: plane, start: at(13), end: at(16), before: "r4"),
                    RecallRevealTarget.Hop(key: "hop:train", movementID: train, start: at(17), end: at(18), before: nil)]
        let rows = [RecallRevealTarget.Row(id: "r1", start: at(9), end: at(10.5), sources: []),
                    RecallRevealTarget.Row(id: "r2", start: at(11.6), end: at(12.6), sources: []),
                    RecallRevealTarget.Row(id: "r3", start: at(12.6), end: at(12.9), sources: []),
                    RecallRevealTarget.Row(id: "r4", start: at(16), end: at(16.5), sources: [])]
        func piece(_ from: Double, _ to: Double, move: UUID?) -> String? {
            RecallRevealTarget.row(hops: hops, rows: rows, movementID: move, span: DateInterval(start: at(from), end: at(to)))
        }
        // A drawn road: its own hop.
        #expect(piece(10.75, 11.6, move: drive) == "hop:drive")
        // A flight, rail ride and the like: the hop of the move they were drawn for, wherever the piece lies in it.
        #expect(piece(13.5, 14, move: plane) == "hop:plane")
        #expect(piece(17.2, 17.8, move: train) == "hop:train")
        // A photo-order link and an unknown straight line carry no move: the hop they overlap, else the group they
        // arrive at (one holding their end), else the group they start after.
        #expect(piece(10.6, 10.75, move: nil) == "r1")
        #expect(piece(12.0, 12.2, move: nil) == "r2")
        #expect(piece(12.9, 13, move: nil) == "r3")
        #expect(piece(14, 15, move: nil) == "hop:plane")
        // After the day's last group, with no hop: the last group; before the first: the first.
        #expect(piece(20, 20.5, move: nil) == "r4")
        #expect(piece(6, 6.5, move: nil) == "r1")
        // A move this day has neither a hop nor a group for still opens by the piece's time.
        #expect(piece(12.7, 12.8, move: UUID()) == "r3")
        // A piece of no length (a join of a photo to a drawn route).
        #expect(piece(11, 11, move: nil) == "hop:drive")
    }

    /// A move starts inside a photo group (its line placed in front of the next group) and the map's
    /// straight link between two photos of that group is clicked: the move's line answers, not the group.
    @Test func aLinkInsideAGroupThatAMoveSharesOpensTheMove() {
        func clock(_ hour: Double, _ minute: Double, _ second: Double = 0) -> Date { at(hour + minute / 60 + second / 3_600) }
        let hops = [RecallRevealTarget.Hop(key: "hop:drive", movementID: UUID(), start: clock(15, 2, 51), end: clock(15, 3, 27), before: "r2")]
        let rows = [RecallRevealTarget.Row(id: "r1", start: clock(15, 1, 33), end: clock(15, 3, 27), sources: []),
                    RecallRevealTarget.Row(id: "r2", start: clock(15, 4, 9), end: clock(15, 10), sources: [])]
        let link = DateInterval(start: clock(15, 2, 53), end: clock(15, 3, 27))
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: link) == "hop:drive")
        // A link inside the group before the move starts still opens the group.
        #expect(RecallRevealTarget.row(hops: hops, rows: rows, movementID: nil, span: DateInterval(start: clock(15, 1, 33), end: clock(15, 2, 0))) == "r1")
    }

    /// With a time to go by and any row at all there is always an answer, for any piece, with a move or without.
    @Test func aPieceWithATimeAlwaysOpensARowWhenTheDayHasRows() {
        let move = UUID()
        let hops = [RecallRevealTarget.Hop(key: "hop:m", movementID: move, start: at(11), end: at(12), before: "r2")]
        let rows = [RecallRevealTarget.Row(id: "r1", start: at(9), end: at(10), sources: []),
                    RecallRevealTarget.Row(id: "r2", start: at(12), end: at(13), sources: [move], takesHops: true),
                    RecallRevealTarget.Row(id: "note", start: at(13), end: at(13.5), sources: [], takesHops: false)]
        for begin in stride(from: 0.0, through: 24.0, by: 0.35) {
            for length in [0.0, 0.05, 0.9, 6] {
                for id in [nil, move, UUID()] {
                    let row = RecallRevealTarget.row(hops: hops, rows: rows, movementID: id, span: DateInterval(start: at(begin), end: at(begin + length)))
                    #expect(row != nil, "begin \(begin) length \(length) move \(String(describing: id))")
                }
            }
        }
        // A day with no rows has nothing to open.
        #expect(RecallRevealTarget.row(hops: [], rows: [], movementID: nil, span: DateInterval(start: at(9), end: at(10))) == nil)
    }

    @Test func onlyTheListThatAnsweredARequestAnswersItAgainOnceBuiltAgain() {
        var ledger = RecallRevealLedger()
        let request = UUID()
        let days = RecallRevealLedger.List(host: "list-a")
        var rebuilt = days
        rebuilt.generation += 1
        #expect(!ledger.isOpen(nil, in: days))
        // Not answered yet: open in any list, also one built after the request (the map pane enlarged).
        #expect(ledger.isOpen(request, in: days))
        #expect(ledger.isOpen(request, in: RecallRevealLedger.List(host: "list-b")))
        ledger.answer(request, in: days)
        // The same list (a day built again on scrolling back) does not jump to it a second time.
        #expect(!ledger.isOpen(request, in: days))
        // The list rebuilt to jump to the request's day answers it, once.
        #expect(ledger.isOpen(request, in: rebuilt))
        ledger.answer(request, in: rebuilt)
        #expect(!ledger.isOpen(request, in: rebuilt))
        #expect(!ledger.isOpen(request, in: days))
        // A list built anew (coming back to the trip, the other layout, another day of the horizontal
        // layout) starts its count again but does not answer it.
        #expect(!ledger.isOpen(request, in: RecallRevealLedger.List(host: "list-b")))
        #expect(!ledger.isOpen(request, in: RecallRevealLedger.List(host: "list-b", generation: 5)))
        // Once the owner scrolled, or another request came, no list answers it.
        var later = rebuilt
        later.generation += 1
        #expect(ledger.isOpen(request, in: later))
        ledger.expire(request)
        #expect(!ledger.isOpen(request, in: later))
        // A new request is open again in any list.
        let next = UUID()
        #expect(ledger.isOpen(next, in: later))
        #expect(ledger.isOpen(next, in: RecallRevealLedger.List(host: "list-b")))
        ledger.expire(nil)
        #expect(ledger.isOpen(next, in: later))
    }

    /// The same line tapped again, after the itinerary answered the first tap, asks anew: every tap is a request
    /// of its own, so the row is lit and brought into view each time.
    @MainActor @Test func theSameLineTappedAgainIsAskedAndAnsweredAgain() {
        let store = ArchiveStore()
        let list = RecallRevealLedger.List(host: "list-a")
        store.requestItineraryReveal()
        let first = store.recallTimelineRevealRequest
        #expect(first != nil)
        #expect(store.itinerary.rowReveal.isOpen(first, in: list))
        store.itinerary.rowReveal.answer(first!, in: list)
        #expect(!store.itinerary.rowReveal.isOpen(first, in: list))
        // The owner taps the very same line: a new request, open in the list that answered the one before.
        store.requestItineraryReveal()
        let second = store.recallTimelineRevealRequest
        #expect(second != nil && second != first)
        #expect(store.itinerary.rowReveal.isOpen(second, in: list))
    }

    @Test func aRowUnderThePinnedHeaderIsNotOnScreen() {
        let row = CGSize(width: 400, height: 200)
        // The viewport begins 50 points into the row, and its top 90 points are under the header: of the
        // row's 150 points in the viewport, only 60 show below the header.
        let bounds = CGRect(x: 0, y: 50, width: 400, height: 800)
        #expect(RecallVisibility.shows(size: row, in: bounds))
        #expect(!RecallVisibility.shows(size: row, in: bounds, topInset: 90))
        // Lower down, clear of the header.
        #expect(RecallVisibility.shows(size: row, in: CGRect(x: 0, y: -300, width: 400, height: 800), topInset: 90))
        // A group taller than the pane, brought to just below the header, is on screen.
        #expect(RecallVisibility.shows(size: CGSize(width: 400, height: 2_000), in: CGRect(x: 0, y: -98, width: 400, height: 800), topInset: 90))
        // Scrolled past.
        #expect(!RecallVisibility.shows(size: row, in: CGRect(x: 0, y: 300, width: 400, height: 800), topInset: 90))
    }

    @Test func aPhotoIsDecodedOnlyWithinAScreenOfWhatShows() {
        let photo = CGSize(width: 400, height: 300)
        // The viewport is 800 high: a photo up to one screen below or above it is near.
        #expect(RecallVisibility.isNear(size: photo, in: CGRect(x: 0, y: 0, width: 400, height: 800)))
        #expect(RecallVisibility.isNear(size: photo, in: CGRect(x: 0, y: -1_500, width: 400, height: 800)))
        #expect(!RecallVisibility.isNear(size: photo, in: CGRect(x: 0, y: -1_700, width: 400, height: 800)))
        #expect(RecallVisibility.isNear(size: photo, in: CGRect(x: 0, y: 1_000, width: 400, height: 800)))
        #expect(!RecallVisibility.isNear(size: photo, in: CGRect(x: 0, y: 1_200, width: 400, height: 800)))
    }

    @Test func theJumpGoesStraightToAPhotoAndIsCorrectedOnceOnlyWhenItsTargetIsNotOnScreen() {
        let photo = UUID()
        // With every photo shown large, straight to the photo, not first to its group.
        // A hop's line, a photo shown large among others, or a group's one large photo, which shows it.
        let first = UUID()
        #expect(RecallRevealJump.target(row: "r", firstPhoto: nil, photo: nil, continuous: false) == .row("r"))
        #expect(RecallRevealJump.target(row: "r", firstPhoto: first, photo: photo, continuous: true) == .photo(photo))
        #expect(RecallRevealJump.target(row: "r", firstPhoto: first, photo: nil, continuous: true) == .photo(first))
        #expect(RecallRevealJump.target(row: "r", firstPhoto: first, photo: photo, continuous: false) == .largePhoto(group: first))
    }

    @Test func aJumpGoesFirstToThePieceThatHoldsItsTarget() {
        let rows = ["r1", "r2", "r3"], hops = [1: ["hop:a", "hop:b"], 2: ["hop:c"]]
        // A row is its own piece; a hop line is in the piece of the row it stands in front of.
        #expect(RecallRowSlot.holding("r2", day: "d", rows: rows, hopsBefore: hops) == RecallRowSlot(day: "d", row: "r2"))
        #expect(RecallRowSlot.holding("hop:b", day: "d", rows: rows, hopsBefore: hops) == RecallRowSlot(day: "d", row: "r2"))
        #expect(RecallRowSlot.holding("hop:c", day: "d", rows: rows, hopsBefore: hops) == RecallRowSlot(day: "d", row: "r3"))
        // A hop after the day's last row, or anything unknown, is at the day's end.
        #expect(RecallRowSlot.holding("hop:z", day: "d", rows: rows, hopsBefore: hops) == RecallRowSlot(day: "d", row: nil))
        // The same row in two days' lists is two pieces.
        #expect(RecallRowSlot.holding("r1", day: "d", rows: rows, hopsBefore: hops) != RecallRowSlot.holding("r1", day: "e", rows: rows, hopsBefore: hops))
    }
}
