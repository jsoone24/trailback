import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// Which rows of a day's itinerary sit one step in under a move's line or a place's heading. Synthetic
/// times and places only.
@Suite struct RecallItineraryGroupsTests {
    private typealias Groups = RecallItineraryGroups
    private static let start = Date(timeIntervalSince1970: 1_781_395_200)
    private func at(_ hour: Double) -> Date { Self.start.addingTimeInterval(hour * 3_600) }
    private func photos(_ from: Double, _ to: Double, place: String? = nil, heading: Bool = false, owner: Bool = false) -> Groups.Row {
        Groups.Row(start: at(from), end: at(to), isPhotos: true, isOwnerBlock: owner, place: place, heading: heading)
    }

    @Test func photosTakenDuringAMoveSitUnderItsLineWhichComesFirst() {
        // Airport, two groups taken aboard, arrival. The flight's line stood in front of the arrival.
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(12, 12.2), photos(14, 15, place: "b", heading: true)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "flight", start: at(9), end: at(13.5), before: 3, from: 0)])
        #expect(layout.head[1] == .move(hop: "flight") && layout.head[2] == .move(hop: "flight"))
        #expect(layout.rows[.move(hop: "flight")] == 1...2)
        // Its line now stands in front of the first photos taken aboard.
        #expect(layout.moved == ["flight": 1])
        #expect(layout.opens(1) && !layout.opens(2))
        // Both places are their own groups, each its heading's photos alone.
        #expect(layout.head[0] == .place(row: 0) && layout.head[3] == .place(row: 3))
    }

    @Test func aMoveWithoutPhotosStaysAPlainLine() {
        let rows = [photos(8, 9, place: "a", heading: true), photos(10, 11, place: "b", heading: true)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "walk", start: at(9.1), end: at(9.9), before: 1)])
        #expect(layout.rows[.move(hop: "walk")] == nil && layout.moved.isEmpty)
        #expect(layout.head[1] == .place(row: 1))
    }

    @Test func theGroupsAMoveJoinsAreNeverUnderIt() {
        // One photo at each end, both inside the hop's time, as a hop runs from one photo to the next.
        let rows = [photos(9, 9, place: "a", heading: true), photos(9.5, 9.5, place: "b", heading: true)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "walk", start: at(9), end: at(9.5), before: 1, from: 0)])
        #expect(layout.rows[.move(hop: "walk")] == nil && layout.moved.isEmpty)
        #expect(layout.head[0] == .place(row: 0) && layout.head[1] == .place(row: 1))
        // A short burst on arrival, ending before the hop's slack runs out, is the group it reaches.
        let arrival = [photos(8, 8.5), photos(9.6, 9.62)]
        let reached = Groups.layout(rows: arrival, hops: [Groups.Hop(key: "ride", start: at(8.6), end: at(9.65), before: 1, from: 0)])
        #expect(reached.head.isEmpty && reached.moved.isEmpty)
        // A short last group that a move to the next day leaves is the group it leaves.
        let evening = [photos(18, 19), photos(21, 21.05)]
        let left = Groups.layout(rows: evening, hops: [Groups.Hop(key: "night", start: at(21), end: at(30), before: nil, from: 1)])
        #expect(left.head.isEmpty && left.moved.isEmpty)
    }

    @Test func aRowReachingPastTheMoveIsNotUnderIt() {
        // The first group starts aboard but goes on after landing; the second lies wholly inside; the
        // last starts as the move ends, at its boundary, and is inside too.
        let rows = [photos(8, 9.5), photos(9.6, 9.8), photos(10, 10)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "ride", start: at(8.5), end: at(10), before: nil, from: 0)])
        #expect(layout.head[0] == nil)
        #expect(layout.rows[.move(hop: "ride")] == 1...2)
        // A line after the day's last row moves up in front of its photos.
        #expect(layout.moved == ["ride": 1])
    }

    @Test func aLineThatWouldMoveDownPastOtherRowsFormsNoGroup() {
        // The line stands in front of row 0, which is not inside it; its photos come only after.
        let rows = [photos(8, 12), photos(10, 10.5)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "odd", start: at(9), end: at(11), before: 0)])
        #expect(layout.rows[.move(hop: "odd")] == nil && layout.moved.isEmpty && layout.head.isEmpty)
    }

    @Test func aMoveWinsOverAPlaceHeadingInsideIt() {
        // A station named on the way: its photos sit under the move, not under a heading of their own.
        let rows = [photos(10, 10.2, place: "station", heading: true), photos(10.4, 10.5, place: "station")]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "train", start: at(9), end: at(11), before: nil)])
        #expect(layout.head[0] == .move(hop: "train") && layout.head[1] == .move(hop: "train"))
        #expect(layout.rows.count == 1)
    }

    @Test func aPlaceTakesItsFollowingGroupsUntilSomethingElse() {
        let rows = [photos(8, 9, place: "a", heading: true), photos(9.2, 9.5, place: "a"),
                    // A row with no place ends it.
                    photos(10, 10.5),
                    photos(11, 11.5, place: "c", heading: true), photos(12, 12.5, place: "c"),
                    // A time zone change is no photo group.
                    Groups.Row(start: at(13), end: at(13), isPhotos: false),
                    photos(14, 15, place: "d", heading: true), photos(15.5, 16, place: "d", owner: true)]
        let layout = Groups.layout(rows: rows, hops: [])
        #expect(layout.rows[.place(row: 0)] == 0...1)
        #expect(layout.head[2] == nil)
        #expect(layout.rows[.place(row: 3)] == 3...4)
        #expect(layout.head[5] == nil)
        // An owner's block at the place stands under it too.
        #expect(layout.rows[.place(row: 6)] == 6...7)
    }

    @Test func aHopLineBetweenTwoGroupsAtOnePlaceEndsThePlace() {
        let rows = [photos(8, 9, place: "a", heading: true), photos(10, 11, place: "a")]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "loop", start: at(9.1), end: at(9.9), before: 1)])
        #expect(layout.rows[.place(row: 0)] == 0...0)
        #expect(layout.head[1] == nil)
    }

    @Test func anAirportsGroupsAfterAHopLineHeadABlockUnderItsNameAgain() {
        func airport(_ from: Double, _ to: Double, heading: Bool = false) -> Groups.Row {
            Groups.Row(start: at(from), end: at(to), isPhotos: true, place: "airport:x", heading: heading, isAirport: true)
        }
        let rows = [airport(8, 8, heading: true), airport(8.4, 10), airport(10, 11)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "walk", start: at(8), end: at(8.4), before: 1, from: 0)])
        #expect(layout.rows[.place(row: 0)] == 0...0)
        #expect(layout.rows[.place(row: 1)] == 1...2)
        #expect(layout.reheaded[1] == 0)
    }

    @Test func anOwnersBlockNeverSitsUnderAMove() {
        let rows = [photos(10, 10.5, owner: true), photos(10.6, 10.8)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "ride", start: at(9), end: at(11), before: nil)])
        #expect(layout.head[0] == nil && layout.rows[.move(hop: "ride")] == 1...1)
    }

    @Test func flightsThatMeetHoldTheirPhotosUnderTheFirstLine() {
        // Two legs the map draws as one flight, with photos aboard each and at the stop between them.
        let joined = DateInterval(start: at(9), end: at(16))
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(12.1, 12.4), photos(14, 15),
                    photos(17, 18, place: "b", heading: true)]
        let hops = [Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 2, from: 0, reach: joined),
                    Groups.Hop(key: "leg2", start: at(12.5), end: at(16), before: 4, from: 2, reach: joined)]
        let layout = Groups.layout(rows: rows, hops: hops)
        #expect(layout.rows[.move(hop: "leg1")] == 1...3)
        #expect(layout.rows[.move(hop: "leg2")] == nil)
        // The later leg has no line of its own: the first leg's stands for the one flight.
        #expect(layout.moved == ["leg1": 1] && layout.folded == ["leg2": "leg1"])
        #expect(layout.head[3] == .move(hop: "leg1") && !layout.opens(3))
        // In the list: the first leg's line in front of row 1, nothing in front of rows 3 and 4.
        var placement = RecallHopPlacement.Result<Line>()
        placement.before[2] = .init(from: 0, hops: [Line(id: "leg1", start: at(9))])
        placement.before[4] = .init(from: 2, hops: [Line(id: "leg2", start: at(12.5))])
        let shown = RecallShownHops(placement, layout: layout, key: \.id, start: \.start)
        #expect(shown.before[1]?.map(\.id) == ["leg1"] && shown.before[3] == nil && shown.before[4] == nil)
        #expect(shown.legs["leg1"]?.map(\.id) == ["leg2"] && shown.byKey["leg2"] == nil)
        // A later leg with no photos taken aboard is folded all the same.
        let late = [Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 2, from: 0, reach: joined),
                    Groups.Hop(key: "leg2", start: at(15.5), end: at(16), before: 4, from: 3, reach: joined)]
        let quiet = Groups.layout(rows: rows, hops: late)
        #expect(quiet.moved == ["leg1": 1] && quiet.folded == ["leg2": "leg1"] && quiet.rows[.move(hop: "leg1")] == 1...3)
    }

    @Test func aGroupsHeadComesAfterTheLinesOutsideItAndItsFoldedLegsShowNone() {
        // A line that reached row 1 outside the move, the move's head moved there, a joined leg folded into it.
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(13, 14)]
        let joined = DateInterval(start: at(9), end: at(14.5))
        let layout = Groups.layout(rows: rows, hops: [
            Groups.Hop(key: "leg1", start: at(9), end: at(11), before: 2, from: 0, reach: joined),
            Groups.Hop(key: "leg2", start: at(9.9), end: at(14.5), before: nil, from: 1, reach: joined)])
        var placement = RecallHopPlacement.Result<Line>()
        placement.before[1] = .init(from: 0, hops: [Line(id: "walk", start: at(9.5))])
        placement.before[2] = .init(from: 0, hops: [Line(id: "leg1", start: at(9))])
        placement.after = .init(from: 1, hops: [Line(id: "leg2", start: at(9.9))])
        let shown = RecallShownHops(placement, layout: layout, key: \.id, start: \.start)
        #expect(layout.moved == ["leg1": 1] && layout.folded == ["leg2": "leg1"])
        #expect(shown.before[1]?.map(\.id) == ["walk", "leg1"] && shown.after.isEmpty && shown.legs["leg1"]?.first?.to == nil)
    }

    @Test func eachHopKeepsItsOwnDepartureSoAnOvernightMoveHoldsItsPhotosAboard() {
        // An overnight bus from row 0, with two groups taken aboard (1, 2), a short taxi from row 2 and the
        // arrival (3). Both lines stood in front of the arrival; the bus leaves row 0, not the taxi's row 2.
        let rows = [photos(5.5, 6, place: "a", heading: true), photos(7, 7.5), photos(8, 8.5), photos(10, 11, place: "b", heading: true)]
        let hops = [Groups.Hop(key: "bus", start: at(6.05), end: at(9.6), before: 3, from: 0),
                    Groups.Hop(key: "taxi", start: at(9.5), end: at(9.95), before: 3, from: 2)]
        let layout = Groups.layout(rows: rows, hops: hops)
        #expect(layout.rows[.move(hop: "bus")] == 1...2 && layout.moved == ["bus": 1])
        #expect(layout.rows[.move(hop: "taxi")] == nil)
    }

    private struct Line { let id: String; let start: Date }

    /// A day with a run of chosen flights (synthetic times and places): a place
    /// at the airport, a move the owner named 비행기 at the gate, photos at the gate, taxiing (the first
    /// leg's own photos, which start the second it leaves), the runway, photos aboard on every leg with a
    /// time zone change among them, and the arrival.
    private func flightDay() -> (rows: [Groups.Row], hops: [Groups.Hop]) {
        func m(_ hour: Double, _ minute: Double) -> Double { hour + minute / 60 }
        let rows = [photos(m(9, 20), m(10, 2.4), place: "dep", heading: true),
                    photos(m(10, 2.5), m(10, 2.7)),
                    photos(m(10, 2.8), m(10, 4.2), place: "dep", heading: true),
                    photos(m(10, 13.5), m(10, 19.1), place: "dep"),
                    photos(m(10, 19.15), m(10, 33.2)),
                    photos(m(10, 33.3), m(10, 33.3), place: "dep", heading: true),
                    photos(m(10, 46.3), m(10, 46.3)),
                    photos(m(11, 33.8), m(11, 33.8)),
                    photos(m(11, 34.05), m(11, 34.05)),
                    photos(m(11, 34.3), m(11, 42.4)),
                    Groups.Row(start: at(m(11, 54)), end: at(m(11, 54)), isPhotos: false, isZoneChange: true),
                    photos(m(11, 54.5), m(11, 59.9)),
                    photos(m(12, 4.6), m(12, 5.6), place: "arr", heading: true)]
        let run = DateInterval(start: at(m(10, 19.15)), end: at(m(12, 5.4)))
        func leg(_ key: String, _ from: Double, _ to: Double, before: Int?, after row: Int?) -> Groups.Hop {
            Groups.Hop(key: key, start: at(from), end: at(to), before: before, from: row, reach: run)
        }
        let hops = [Groups.Hop(key: "walk", start: at(m(10, 0.6)), end: at(m(10, 2.5)), before: 1, from: 0),
                    Groups.Hop(key: "gate", start: at(m(10, 2.5)), end: at(m(10, 2.7)), before: 2, from: 1),
                    leg("taxi", m(10, 19.15), m(10, 33.3), before: 5, after: 4),
                    leg("climb", m(10, 33.3), m(11, 33.8), before: 7, after: 6),
                    leg("jump", m(11, 33.8), m(11, 34.05), before: 8, after: 7),
                    leg("drift", m(11, 34.05), m(11, 34.3), before: 9, after: 8),
                    leg("cruise", m(11, 42.4), m(11, 54.5), before: 11, after: 9),
                    leg("land", m(11, 59.6), m(12, 5.4), before: 12, after: 11)]
        return (rows, hops)
    }

    @Test func aRunOfJoinedFlightsHoldsEveryPhotoTakenDuringItUnderOneLine() {
        let day = flightDay()
        let layout = Groups.layout(rows: day.rows, hops: day.hops)
        // The taxiing photos, the runway, every photo aboard and the time zone change sit under the first
        // leg's line, which stands in front of the taxiing photos.
        #expect(layout.rows[.move(hop: "taxi")] == 4...11)
        #expect((4...11).allSatisfy { layout.head[$0] == .move(hop: "taxi") })
        #expect(layout.moved["taxi"] == 4)
        // No later leg heads a group of its own.
        #expect(["climb", "jump", "drift", "cruise", "land"].allSatisfy { layout.rows[.move(hop: $0)] == nil })
        // The arrival keeps its own place; the gate's photos before take-off stay at the departure place.
        #expect(layout.head[12] == .place(row: 12) && layout.rows[.place(row: 2)] == 2...3)
        // The runway photos name no place inside the run.
        #expect(layout.unheaded == [5] && layout.reheaded.isEmpty)
        // One line for the run: every later leg is folded into the first leg's.
        #expect(layout.folded == ["climb": "taxi", "jump": "taxi", "drift": "taxi", "cruise": "taxi", "land": "taxi"])
        var placement = RecallHopPlacement.Result<Line>()
        for hop in day.hops { placement.before[hop.before!, default: .init(from: hop.from, hops: [])] = .init(from: hop.from, hops: [Line(id: hop.key, start: hop.start)]) }
        let shown = RecallShownHops(placement, layout: layout, key: \.id, start: \.start)
        #expect(shown.before[1]?.map(\.id) == ["walk"] && shown.before[2]?.map(\.id) == ["gate"] && shown.before[4]?.map(\.id) == ["taxi"])
        #expect(shown.before.keys.sorted() == [1, 2, 4] && shown.after.isEmpty)
        // The run's line knows the legs it stands for, the last of which reaches the arrival.
        #expect(shown.legs["taxi"]?.map(\.id) == ["climb", "jump", "drift", "cruise", "land"] && shown.legs["taxi"]?.last?.to == 12)
        // A map click on a later leg lands on the run's line.
        #expect(shown.shownKey("cruise") == "taxi" && shown.shownKey("walk") == "walk")
        #expect(RecallRowSlot.holding(shown.shownKey("land"), day: "d", rows: day.rows.indices.map { "r\($0)" }, hopsBefore: shown.keysBefore)
            == RecallRowSlot(day: "d", row: "r4"))
    }

    @Test func aRunWithoutPhotosAboardIsStillOneLine() {
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(17, 18, place: "b", heading: true)]
        let run = DateInterval(start: at(9), end: at(16))
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 1, from: 0, reach: run),
                                                      Groups.Hop(key: "leg2", start: at(12.1), end: at(16), before: 1, from: 0, reach: run)])
        #expect(layout.folded == ["leg2": "leg1"] && layout.rows.keys.allSatisfy { if case .move = $0 { false } else { true } })
    }

    @Test func thePlaceARunLandsInIsNamedAgainAfterIt() {
        // The last photos taken in the run were already at the arrival place, whose heading they carried:
        // the next photos there name it again.
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(15.5, 15.9, place: "b", heading: true),
                    photos(16.5, 17, place: "b")]
        let run = DateInterval(start: at(9), end: at(16))
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 2, from: 0, reach: run),
                                                      Groups.Hop(key: "leg2", start: at(12.1), end: at(16), before: 3, from: 1, reach: run)])
        #expect(layout.rows[.move(hop: "leg1")] == 1...2 && layout.unheaded == [2])
        #expect(layout.reheaded == [3: 2] && layout.rows[.place(row: 3)] == 3...3)
    }


    @Test func aMovesLineStandsInFrontOfItsPhotosAndTheMapFindsItThere() {
        // The overnight bus and the taxi stood in front of the arrival (row 3); the bus heads rows 1...2.
        let rows = [photos(5.5, 6, place: "a", heading: true), photos(7, 7.5), photos(8, 8.5), photos(10, 11, place: "b", heading: true)]
        let bus = Line(id: "bus", start: at(6.05)), taxi = Line(id: "taxi", start: at(9.5))
        var placement = RecallHopPlacement.Result<Line>()
        placement.before[3] = .init(from: 2, placed: [(bus, 0), (taxi, 2)])
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "bus", start: at(6.05), end: at(9.6), before: 3, from: 0),
                                                      Groups.Hop(key: "taxi", start: at(9.5), end: at(9.95), before: 3, from: 2)])
        let shown = RecallShownHops(placement, layout: layout, key: \.id, start: \.start)
        #expect(shown.before[1]?.map(\.id) == ["bus"] && shown.before[3]?.map(\.id) == ["taxi"] && shown.after.isEmpty)
        // Each keeps the groups it joins, for its places, wherever its line stands.
        #expect(shown.byKey["bus"]?.from == 0 && shown.byKey["bus"]?.to == 3 && shown.byKey["taxi"]?.from == 2)
        // A map click on the bus comes to the piece of the group's first row, where its line now stands.
        let ids = ["r0", "r1", "r2", "r3"]
        #expect(RecallRowSlot.holding("bus", day: "d", rows: ids, hopsBefore: shown.keysBefore) == RecallRowSlot(day: "d", row: "r1"))
        #expect(RecallRowSlot.holding("taxi", day: "d", rows: ids, hopsBefore: shown.keysBefore) == RecallRowSlot(day: "d", row: "r3"))
    }

    @Test func aLineAfterTheDaysLastRowMovesUpInFrontOfItsPhotos() {
        let rows = [photos(18, 19, place: "a", heading: true), photos(21, 21.5)]
        let night = Line(id: "night", start: at(20))
        var placement = RecallHopPlacement.Result<Line>()
        placement.after = .init(from: 0, hops: [night])
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "night", start: at(20), end: at(30), before: nil, from: 0)])
        let shown = RecallShownHops(placement, layout: layout, key: \.id, start: \.start)
        #expect(shown.before[1]?.map(\.id) == ["night"] && shown.after.isEmpty && shown.byKey["night"]?.to == nil)
        #expect(RecallRowSlot.holding("night", day: "d", rows: ["r0", "r1"], hopsBefore: shown.keysBefore) == RecallRowSlot(day: "d", row: "r1"))
    }

    @Test func aBoardingPassesFlightKeepsItsPhotosOutOfTheGroups() {
        func context(_ basis: RecallPhotoEpisodeContext.Basis, _ mode: TravelMode) -> RecallPhotoEpisodeContext {
            RecallPhotoEpisodeContext(id: UUID(), sourceID: UUID(), reviewID: nil, basis: basis, title: "t", start: at(9), end: at(12),
                coordinate: nil, radiusMeters: 0, mode: mode, sourcePath: "test")
        }
        // Its photos stand under the flight's own line: no move or place takes them in.
        #expect(!Groups.sits(hasPhotos: true, inDay: true, context: context(.ticketFlight, .flight)))
        #expect(Groups.sits(hasPhotos: true, inDay: true, context: context(.reviewedVisit, .unknown)))
        #expect(Groups.sits(hasPhotos: true, inDay: true, context: nil))
        // Photos moved here from another day, and a row with no photos, sit in none either.
        #expect(!Groups.sits(hasPhotos: true, inDay: false, context: nil) && !Groups.sits(hasPhotos: false, inDay: true, context: nil))
        let boarded = Groups.Row(start: at(10), end: at(10.5), isPhotos: Groups.sits(hasPhotos: true, inDay: true, context: context(.ticketFlight, .flight)))
        let layout = Groups.layout(rows: [boarded, photos(11, 11.2)], hops: [Groups.Hop(key: "ride", start: at(9), end: at(12), before: nil)])
        #expect(layout.head[0] == nil && layout.rows[.move(hop: "ride")] == 1...1)
    }

    @Test func anOwnersPlaceNamingAnotherPlaceEndsAPlace() {
        func at(_ place: String, _ from: Double, heading: Bool = false, stops: [String] = []) -> Groups.Row {
            var row = photos(from, from + 0.5, place: place, heading: heading)
            row.title = heading ? place.uppercased() : nil
            row.stops = stops
            return row
        }
        // A 위치 of the same name stands inside the stay; one naming a café there ends it.
        let rows = [at("a", 8, heading: true), at("a", 9, stops: ["A"]), at("a", 10, stops: ["café"]), at("a", 11)]
        let layout = Groups.layout(rows: rows, hops: [])
        #expect(layout.rows[.place(row: 0)] == 0...1)
        #expect(layout.head[2] == nil && layout.head[3] == nil)
        // One in front of the heading itself stands before the place: it does not end it.
        let opening = Groups.layout(rows: [at("a", 8, heading: true, stops: ["café"]), at("a", 9)], hops: [])
        #expect(opening.rows[.place(row: 0)] == 0...1)
    }

    @Test func anotherMovesLineEndsAMoveGroupThere() {
        // A bus with three groups taken aboard; a walk at a stop on the way reached the third.
        let rows = [photos(5.5, 6, place: "a", heading: true), photos(7, 7.5), photos(8, 8.5), photos(9, 9.2),
                    photos(10, 11, place: "b", heading: true)]
        let hops = [Groups.Hop(key: "bus", start: at(6.05), end: at(9.6), before: 4, from: 0),
                    Groups.Hop(key: "walk", start: at(8.6), end: at(8.95), before: 3, from: 2)]
        let layout = Groups.layout(rows: rows, hops: hops)
        #expect(layout.rows[.move(hop: "bus")] == 1...2 && layout.moved == ["bus": 1])
        #expect(layout.head[3] == nil)
        // A line standing in front of the move's first row stays outside it, before its head.
        let walkFirst = [Groups.Hop(key: "bus", start: at(6.05), end: at(9.6), before: 4, from: 0),
                         Groups.Hop(key: "walk", start: at(6.5), end: at(6.95), before: 1, from: 0)]
        let opened = Groups.layout(rows: rows, hops: walkFirst)
        #expect(opened.rows[.move(hop: "bus")] == 1...3 && opened.moved == ["bus": 1])
        var placement = RecallHopPlacement.Result<Line>()
        placement.before[1] = .init(from: 0, hops: [Line(id: "walk", start: at(6.5))])
        placement.before[4] = .init(from: 3, placed: [(Line(id: "bus", start: at(6.05)), 0)])
        let shown = RecallShownHops(placement, layout: opened, key: \.id, start: \.start)
        #expect(shown.before[1]?.map(\.id) == ["walk", "bus"])
    }

    @Test func aTimeZoneChangeInsideJoinedFlightsStaysInTheirGroup() {
        // A time zone change between the photos taken aboard each leg sits in the one flight's group.
        let joined = DateInterval(start: at(9), end: at(16))
        let zone = Groups.Row(start: at(12.2), end: at(12.2), isPhotos: false, isZoneChange: true)
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), zone, photos(14, 15), photos(17, 18, place: "b", heading: true)]
        let legs = [Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 3, from: 0, reach: joined),
                    Groups.Hop(key: "leg2", start: at(12.5), end: at(16), before: 4, from: 1, reach: joined)]
        let layout = Groups.layout(rows: rows, hops: legs)
        #expect(layout.rows[.move(hop: "leg1")] == 1...3 && layout.head[2] == .move(hop: "leg1") && layout.rows[.move(hop: "leg2")] == nil)
        #expect(layout.moved == ["leg1": 1] && layout.folded == ["leg2": "leg1"])
        // One last in the run's time, with no photos after it, closes its group: the clock changed aboard.
        let trailing = Groups.layout(rows: [rows[0], rows[1], zone, rows[4]], hops: legs.map {
            Groups.Hop(key: $0.key, start: $0.start, end: $0.end, before: 3, from: 0, reach: joined) })
        #expect(trailing.rows[.move(hop: "leg1")] == 1...2 && trailing.head[2] == .move(hop: "leg1"))
        // Any other row without photos after the last photos aboard stays out.
        let after = Groups.layout(rows: [rows[0], rows[1], Groups.Row(start: at(12.2), end: at(12.2), isPhotos: false), rows[4]], hops: legs.map {
            Groups.Hop(key: $0.key, start: $0.start, end: $0.end, before: 3, from: 0, reach: joined) })
        #expect(after.rows[.move(hop: "leg1")] == 1...1 && after.head[2] == nil)
        // Any other row between photos taken aboard stays in the group too: a boarding pass's flight, the
        // owner's block (with its heading hidden), photos moved in from another day, whose time is not the run's.
        let between = [Groups.Row(start: at(12.2), end: at(12.2), isPhotos: false),
                       photos(12.2, 12.4, place: "x", heading: true, owner: true),
                       Groups.Row(start: at(30), end: at(31), isPhotos: false, place: "y", heading: true)]
        for row in between {
            let other = Groups.layout(rows: [rows[0], rows[1], row, rows[3], rows[4]], hops: legs)
            #expect(other.rows[.move(hop: "leg1")] == 1...3 && other.head[3] == .move(hop: "leg1") && other.head[2] == .move(hop: "leg1"))
            #expect(other.unheaded == (row.heading ? [2] : []) && other.rows[.place(row: 2)] == nil)
        }
        // A plain move is still ended by a time zone change.
        let plain = Groups.layout(rows: rows, hops: [Groups.Hop(key: "bus", start: at(9), end: at(16), before: 4, from: 0)])
        #expect(plain.rows[.move(hop: "bus")] == 1...1)
        // A flight keeps one in its time, and is ended by one after it.
        let flight = Groups.layout(rows: rows, hops: [Groups.Hop(key: "flight", start: at(9), end: at(16), before: 4, from: 0, flies: true)])
        #expect(flight.rows[.move(hop: "flight")] == 1...3)
        let late = Groups.Row(start: at(16.5), end: at(16.5), isPhotos: false, isZoneChange: true)
        let ended = Groups.layout(rows: [rows[0], rows[1], late, rows[3], rows[4]],
                                  hops: [Groups.Hop(key: "flight", start: at(9), end: at(11), before: 4, from: 0, flies: true)])
        #expect(ended.rows[.move(hop: "flight")] == 1...1)
    }

    @Test func photosStillInARunPastAnotherMovesLineNameNoPlace() {
        // A walk's line the owner placed inside the run stands between its photos: the run's group ends there,
        // but the photos after it, still taken in the run's time, name no place; the arrival after the run does.
        let joined = DateInterval(start: at(9), end: at(16))
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(13, 13.5, place: "x", heading: true),
                    photos(17, 18, place: "b", heading: true)]
        let layout = Groups.layout(rows: rows, hops: [
            Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 3, from: 0, reach: joined),
            Groups.Hop(key: "leg2", start: at(12.5), end: at(16), before: 3, from: 1, reach: joined),
            Groups.Hop(key: "walk", start: at(12), end: at(12.1), before: 2, from: 1)])
        #expect(layout.rows[.move(hop: "leg1")] == 1...1)
        #expect(layout.unheaded == [2] && layout.head[2] == nil && layout.rows[.place(row: 2)] == nil)
        #expect(layout.head[3] == .place(row: 3))
    }

    @Test func aRowALaterMoveTakesIsNotNamedAgainAfterARun() {
        // The run's last photos were at the arrival place; the next photos there were taken during a bus ride
        // that left after the run: they sit under the bus's line, with no place heading inside it.
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(15.5, 15.9, place: "b", heading: true),
                    photos(16.5, 17, place: "b"), photos(18.5, 19, place: "c", heading: true)]
        let run = DateInterval(start: at(9), end: at(16))
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 2, from: 0, reach: run),
                                                      Groups.Hop(key: "leg2", start: at(12.1), end: at(16), before: 3, from: 1, reach: run),
                                                      Groups.Hop(key: "bus", start: at(16.2), end: at(18), before: 4, from: 2)])
        #expect(layout.rows[.move(hop: "leg1")] == 1...2 && layout.rows[.move(hop: "bus")] == 3...3)
        #expect(layout.reheaded.isEmpty && layout.rows[.place(row: 3)] == nil)
    }

    @Test func theRunsFirstFlightLeadsItsLineNotAnEarlierMove() {
        // A short move the app left at the run's start second (taxiing) sorts first; the owner's first flight
        // is the one the run's line stands for, and the taxi folds into it.
        let rows = [photos(8, 8.5, place: "a", heading: true), photos(10, 10.5), photos(14, 15), photos(17, 18, place: "b", heading: true)]
        let run = DateInterval(start: at(9), end: at(16))
        let layout = Groups.layout(rows: rows, hops: [
            Groups.Hop(key: "a-taxi", start: at(9), end: at(9.1), before: 1, from: 0, reach: run),
            Groups.Hop(key: "leg1", start: at(9), end: at(12), before: 2, from: 0, reach: run, leads: true),
            Groups.Hop(key: "leg2", start: at(12.5), end: at(16), before: 3, from: 1, reach: run)])
        #expect(layout.folded == ["a-taxi": "leg1", "leg2": "leg1"])
        #expect(layout.rows[.move(hop: "leg1")] == 1...2 && layout.moved == ["leg1": 1])
        var placement = RecallHopPlacement.Result<Line>()
        placement.before[1] = .init(from: 0, hops: [Line(id: "a-taxi", start: at(9))])
        placement.before[2] = .init(from: 0, hops: [Line(id: "leg1", start: at(9))])
        placement.before[3] = .init(from: 1, hops: [Line(id: "leg2", start: at(12.5))])
        let shown = RecallShownHops(placement, layout: layout, key: \.id, start: \.start)
        #expect(shown.before[1]?.map(\.id) == ["leg1"] && shown.legs["leg1"]?.map(\.id) == ["a-taxi", "leg2"])
        // Without the lead on this day (the run began the day before), its earliest hop stands for it.
        let alone = Groups.layout(rows: rows, hops: [Groups.Hop(key: "a-taxi", start: at(9), end: at(9.1), before: 1, from: 0, reach: run),
                                                     Groups.Hop(key: "leg2", start: at(12.5), end: at(16), before: 3, from: 1, reach: run)])
        #expect(alone.folded == ["leg2": "a-taxi"])
    }

    @Test func aRunsLineOffersToSaveAModeTriedOnAnyOfItsLegs() {
        // The first leg is saved as a flight; the second was tried as one on its own row and joined the run.
        let saved = RecallRunModes(current: .flight, unsaved: nil, saved: .flight, drawn: .flight)
        let tried = RecallRunModes(current: .flight, unsaved: .flight, saved: nil, drawn: .flight)
        #expect(RecallRunModes.combine([saved, tried]) == RecallRunModes(current: .flight, unsaved: .flight, saved: nil, drawn: .flight))
        // Saved alike, the run is saved; legs that differ show no one mode as the run's.
        #expect(RecallRunModes.combine([saved, saved]) == saved)
        let road = RecallRunModes(current: .road, unsaved: nil, saved: .road, drawn: .road)
        #expect(RecallRunModes.combine([saved, road]) == RecallRunModes(current: nil, unsaved: nil, saved: nil, drawn: nil))
        #expect(RecallRunModes.combine([]) == RecallRunModes(current: nil, unsaved: nil, saved: nil, drawn: nil))
    }

    @Test func aMapClickOnAMovedLineLandsOnItsGroupsFirstRow() {
        // The map's request is answered from where the lines stood (`RecallRevealTarget`), then found where
        // they are shown: the bus's line now stands in front of the first photos taken aboard.
        let rows = [photos(5.5, 6, place: "a", heading: true), photos(7, 7.5), photos(8, 8.5), photos(10, 11, place: "b", heading: true)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "bus", start: at(6.05), end: at(9.6), before: 3, from: 0)])
        var placement = RecallHopPlacement.Result<Line>()
        placement.before[3] = .init(from: 0, hops: [Line(id: "bus", start: at(6.05))])
        let shown = RecallShownHops(placement, layout: layout, key: \.id, start: \.start)
        let ids = ["r0", "r1", "r2", "r3"], bus = UUID()
        let targets = [RecallRevealTarget.Hop(key: "bus", movementID: bus, start: at(6.05), end: at(9.6), before: "r3")]
        let reading = zip(ids, rows).map { RecallRevealTarget.Row(id: $0, start: $1.start, end: $1.end, sources: []) }
        for (movementID, span) in [(Optional(bus), DateInterval(start: at(7.2), end: at(7.3))), (nil, DateInterval(start: at(9), end: at(9.6)))] {
            let key = RecallRevealTarget.row(hops: targets, rows: reading, movementID: movementID, span: span)
            #expect(key == "bus")
            #expect(RecallRowSlot.holding(key ?? "", day: "d", rows: ids, hopsBefore: shown.keysBefore) == RecallRowSlot(day: "d", row: "r1"))
        }
    }

    @Test func aLongSlowHopIsAStayThatHoldsNoPhotos() {
        // 21 km over 12 hours with a whole day's 200 photos in its time: a day of sightseeing, not a move.
        let stays = Groups.stays(meters: 21_000, seconds: 12 * 3_600, owner: false, flight: false)
        #expect(stays)
        let rows = [photos(6.5, 6.9), photos(7, 19.1), photos(19.3, 20)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "day", start: at(6.98), end: at(19.3), before: 2, from: 0, holds: !stays)])
        #expect(layout.rows[.move(hop: "day")] == nil && layout.head[1] == nil)
        // Its line stands alone where it starts, in front of the first photos in its time, so its times
        // never run backwards against them.
        #expect(layout.moved == ["day": 1])
        var placement = RecallHopPlacement.Result<Line>()
        placement.before[2] = .init(from: 0, hops: [Line(id: "day", start: at(6.98))])
        #expect(RecallShownHops(placement, layout: layout, key: \.id, start: \.start).keysBefore == [1: ["day"]])
        // Photos put in it, between its start and those photos, land right under its line.
        let ids = [UUID(), UUID(), UUID()], times = [ids[0]: at(6.9), ids[1]: at(7), ids[2]: at(19.3)]
        let spot = RecallItineraryBlocks.spanGap(DateInterval(start: at(6.98), end: at(7)), dayOrder: ids, times: times)
        #expect(spot.before == ids[0] && spot.after == ids[1])
        // Another line standing between keeps it where it was.
        let kept = Groups.layout(rows: rows + [photos(19.5, 20)], hops: [
            Groups.Hop(key: "day", start: at(6.98), end: at(19.3), before: 3, from: 0, holds: false),
            Groups.Hop(key: "bus", start: at(19.15), end: at(19.25), before: 2, from: 1)])
        #expect(kept.moved["day"] == nil)
        // A flight, or a hop whose mode the owner chose, stays a move however slow it reads.
        #expect(!Groups.stays(meters: 21_000, seconds: 12 * 3_600, owner: true, flight: false))
        #expect(!Groups.stays(meters: 21_000, seconds: 12 * 3_600, owner: false, flight: true))
        // A slow crossing by ferry, or a walk with positions along the way (a loop ending near its start),
        // is a move too.
        #expect(!Groups.stays(meters: 15_000, seconds: 5 * 3_600, owner: false, flight: false, mode: .ferry))
        #expect(!Groups.stays(meters: 3_000, seconds: 1.5 * 3_600, owner: false, flight: false, between: 40, mode: .walking))
        #expect(Groups.stays(meters: 3_000, seconds: 1.5 * 3_600, owner: false, flight: false, between: 0, mode: .walking))
    }

    @Test func aShortWalkStaysAMoveHoldingItsPhotos() {
        // 2.5 km in 30 minutes: under an hour, so a move whatever its pace.
        let stays = Groups.stays(meters: 2_500, seconds: 30 * 60, owner: false, flight: false)
        #expect(!stays)
        let rows = [photos(9, 9.5), photos(9.7, 9.8), photos(10.2, 11)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "walk", start: at(9.55), end: at(10.05), before: 2, from: 0, holds: !stays)])
        #expect(layout.rows[.move(hop: "walk")] == 1...1 && layout.moved == ["walk": 1])
        // Fast enough over hours, a bus tour's hop is a move too.
        #expect(!Groups.stays(meters: 60_000, seconds: 3 * 3_600, owner: false, flight: false))
    }

    @Test func groupsNamedByTheirAreaArePlacesOneBlockPerRun() {
        func area(_ name: String, _ from: Double, _ to: Double, heading: Bool = false) -> Groups.Row {
            var row = photos(from, to, place: "area:" + name, heading: heading)
            row.title = heading ? name + " 주변" : nil
            row.isArea = true
            return row
        }
        // One area twice in a row, a short walk, a second area, a walk with photos, a third area;
        // then photos without a position.
        let rows = [area("Ardenvale", 9, 9.5, heading: true), area("Ardenvale", 9.6, 10), area("Old Quarter", 10.5, 11.5, heading: true),
                    area("Old Quarter", 11.7, 11.8, heading: true), area("Millbrook", 12.5, 13, heading: true), photos(14, 15)]
        let hops = [Groups.Hop(key: "walk", start: at(10.05), end: at(10.45), before: 2, from: 1),
                    Groups.Hop(key: "stroll", start: at(11.55), end: at(12.45), before: 4, from: 2)]
        let layout = Groups.layout(rows: rows, hops: hops)
        // The same area's groups are one 장소 block; the walk between two areas stays its own line.
        #expect(layout.rows[.place(row: 0)] == 0...1 && layout.rows[.place(row: 2)] == 2...2 && layout.rows[.place(row: 4)] == 4...4)
        #expect(layout.rows[.move(hop: "walk")] == nil)
        // Photos taken on the way sit under the move and name no place; the group without a position stays loose.
        #expect(layout.rows[.move(hop: "stroll")] == 3...3 && layout.unheaded == [3])
        #expect(layout.head[5] == nil)
        // The same area again after a walk names it again, as a block of its own.
        let again = Groups.layout(rows: [area("Ardenvale", 9, 9.5, heading: true), area("Ardenvale", 10, 10.5)],
                                  hops: [Groups.Hop(key: "loop", start: at(9.55), end: at(9.95), before: 1, from: 0)])
        #expect(again.rows[.place(row: 0)] == 0...0 && again.rows[.place(row: 1)] == 1...1 && again.reheaded == [1: 0])
        // An explicit place still heads its own block between areas.
        let named = Groups.layout(rows: [area("Ardenvale", 9, 9.5, heading: true), photos(9.6, 10, place: "museum", heading: true),
                                         area("Ardenvale", 10.1, 10.5, heading: true)], hops: [])
        #expect(named.rows[.place(row: 0)] == 0...0 && named.rows[.place(row: 1)] == 1...1 && named.rows[.place(row: 2)] == 2...2)
    }

    @Test func aBlockRenamedAtItsStartStillHeadsItsPlace() {
        // A group going on in an area after a walk, renamed by a 위치 at its very start, keeps its block.
        var renamed = photos(10, 10.5, place: "a")
        renamed.stops = ["café"]
        renamed.namedAtStart = true
        renamed.isArea = true
        var first = photos(8, 9, place: "a", heading: true)
        first.title = "A 주변"
        first.isArea = true
        let layout = Groups.layout(rows: [first, renamed], hops: [Groups.Hop(key: "loop", start: at(9.1), end: at(9.9), before: 1, from: 0)])
        #expect(layout.rows[.place(row: 1)] == 1...1)
        // A 위치 naming another place in front of it, not at its start, ends the place there.
        renamed.namedAtStart = false
        #expect(Groups.layout(rows: [first, renamed], hops: [Groups.Hop(key: "loop", start: at(9.1), end: at(9.9), before: 1, from: 0)]).head[1] == nil)
    }

    @Test func onlyTheRowsThatWouldRunBackwardsReadInTheZoneAFlightLandsIn() {
        // Wall-clock readings in hours of the day. A night flight west, three hours back: photos on the
        // ground at 00:02–03:07, two taken aboard at 08:24 and 10:17 (05:24 and 07:17 where it lands),
        // landing at 08:43 there.
        func span(_ a: Double, _ b: Double) -> (start: Date, end: Date) { (at(a), at(b)) }
        let own = [span(0.03, 3.12), span(8.4, 8.4), span(10.28, 10.28)]
        let west = own.map { (start: $0.start.addingTimeInterval(-3 * 3_600), end: $0.end.addingTimeInterval(-3 * 3_600)) }
        let first = Groups.arrivalZoneStart(own: own, arrival: west, change: at(8.72))
        // The photos on the ground keep their own time, on their own date; those aboard read 05:24, 07:17.
        #expect(first == 1)
        #expect(west[0].start < at(0))
        // A flight east, to a zone ahead: nothing changes zone, the 시간대 이동 jumps forward after them.
        let east = own.map { (start: $0.start.addingTimeInterval(3 * 3_600), end: $0.end.addingTimeInterval(3 * 3_600)) }
        #expect(Groups.arrivalZoneStart(own: own, arrival: east, change: at(14)) == own.count)
        // With nothing kept that would read in order, every row reads where it lands, as one clock.
        #expect(Groups.arrivalZoneStart(own: [span(9, 9)], arrival: [span(6, 6)], change: at(6.5)) == 0)
    }

    // MARK: Rides

    /// A ride cut into one-minute legs wherever its speed changed: a group at the stop it leaves (row 0, one
    /// photo the second the ride starts), one area group at each leg's end (rows 1–5), the group where it
    /// arrives (row 6). `pace` in metres a second along the legs; `gap` between legs, in seconds, covered at
    /// the same pace, or standing `still`.
    private func ride(pace: Double, gap: TimeInterval = 0.5, still: Bool = false, owners: [String?] = Array(repeating: nil, count: 6)) throws
        -> (rows: [Groups.Row], legs: [Groups.Leg], keys: [String]) {
        let leave = at(16), minute: TimeInterval = 60
        func time(_ leg: Int) -> Date { leave.addingTimeInterval(Double(leg) * (minute + gap)) }
        // Along one meridian, at `pace` from the ride's start, about 111,195 m a degree; standing still, the
        // gaps before `time` cover no ground.
        func place(_ time: Date) throws -> GeoCoordinate {
            let elapsed = time.timeIntervalSince(leave), gaps = still ? (elapsed / (minute + gap)).rounded(.down) * gap : 0
            return try GeoCoordinate(latitude: 10 + pace * (elapsed - gaps) / 111_195, longitude: 20)
        }
        var rows = [photos(16, 16, place: "stop", heading: true)]
        for leg in 1...5 {
            var row = Groups.Row(start: time(leg) - gap, end: time(leg) - gap, isPhotos: true, place: "area:on-the-way", heading: leg == 1)
            row.isArea = true
            rows.append(row)
        }
        rows.append(Groups.Row(start: time(6) - gap, end: time(6) + 600, isPhotos: true, place: "arrival", heading: true))
        let legs = try (0..<6).map { leg in
            Groups.Leg(start: time(leg), end: time(leg) + minute, before: leg + 1, from: leg, owner: owners[leg],
                       departs: try place(time(leg)), arrives: try place(time(leg) + minute))
        }
        return (rows, legs, (0..<6).map { "leg\($0)" })
    }
    /// The grouping of `rows` with the day's rides folded, each leg taking its ride's span as the view does.
    private func folded(_ rows: [Groups.Row], _ legs: [Groups.Leg], rides: [DateInterval]) -> Groups.Layout {
        Groups.layout(rows: rows, hops: legs.enumerated().map { index, leg in
            let run = Groups.run(over: leg.start, leg.end, in: rides)
            return Groups.Hop(key: "leg\(index)", start: leg.start, end: leg.end, before: leg.before, from: leg.from, reach: run, rides: run != nil)
        })
    }

    @Test func shortLegsFasterThanAWalkWithPhotosOnTheWayAreOneMove() throws {
        let (rows, legs, keys) = try ride(pace: 4)
        let rides = Groups.rides(legs: legs, rows: rows)
        #expect(rides == [DateInterval(start: legs[0].start, end: legs[5].end)])
        let layout = folded(rows, legs, rides: rides)
        // One line, the first leg's, holds every group taken on the way.
        #expect(layout.rows[.move(hop: "leg0")] == 1...5)
        #expect(Set(layout.folded.keys) == Set(keys.dropFirst()) && Set(layout.folded.values) == ["leg0"])
        #expect((1...5).allSatisfy { layout.unheaded.contains($0) })
        // The group at the stop it leaves stays a place, though its photo was taken the second it left; so
        // does the group where it arrives.
        #expect(layout.head[0] == .place(row: 0) && layout.head[6] == .place(row: 6))
    }

    @Test func legsAtAWalksPaceStayPlaces() throws {
        let (rows, legs, _) = try ride(pace: 1.5)
        #expect(Groups.rides(legs: legs, rows: rows).isEmpty)
        // Unfolded, each leg's group is no move's: the area heads a place of its own.
        let layout = folded(rows, legs, rides: [])
        #expect(layout.rows[.move(hop: "leg0")] == nil && layout.folded.isEmpty)
    }

    @Test func aPlaceOrTheOwnersBlockBetweenLegsEndsTheRide() throws {
        // Fast enough that three legs alone cover a ride's least ground.
        let (rows, legs, _) = try ride(pace: 6)
        var named = rows
        named[3] = Groups.Row(start: rows[3].start, end: rows[3].end, isPhotos: true, place: "museum", heading: true)
        var owned = rows
        owned[3].isOwnerBlock = true
        var stopped = rows
        stopped[3].stops = ["a place of the owner's"]
        var landmark = rows
        landmark[3].isLandmark = true
        for changed in [named, owned, stopped, landmark] {
            let rides = Groups.rides(legs: legs, rows: changed)
            // Legs on either side of the row are never one line; each side, still fast, is a ride of its own.
            #expect(Groups.run(over: legs[2].start, legs[3].end, in: rides) == nil)
            #expect(!rides.isEmpty)
        }
    }

    @Test func differentOwnerChoicesKeepLegsApartAndTheSameChoiceKeepsThemOne() throws {
        let rail = TravelMode.rail.rawValue, road = TravelMode.road.rawValue
        let (rows, mixed, _) = try ride(pace: 4, owners: [rail, nil, rail, road, nil, road])
        let apart = Groups.rides(legs: mixed, rows: rows)
        #expect(Groups.run(over: mixed[2].start, mixed[3].end, in: apart) == nil)
        // A mode chosen on the ride's line is saved on every leg: the ride stays one line.
        let (_, chosen, _) = try ride(pace: 4, owners: Array(repeating: rail, count: 6))
        #expect(Groups.rides(legs: chosen, rows: rows) == [DateInterval(start: chosen[0].start, end: chosen[5].end)])
    }

    @Test func legsWithAStopBetweenThemAreNoRide() throws {
        // Standing still between legs, as at a stop with photos taken there.
        let (rows, legs, _) = try ride(pace: 4, gap: 20, still: true)
        #expect(Groups.rides(legs: legs, rows: rows).isEmpty)
        // Longer than a short gap on the way, even when the ground between them is covered fast.
        let (late, apart, _) = try ride(pace: 6, gap: 90)
        #expect(Groups.rides(legs: apart, rows: late).isEmpty)
        // A stay the analysis found in a gap is a stop: the legs on either side are rides of their own.
        let (gapped, moving, _) = try ride(pace: 6, gap: 20)
        let stop = DateInterval(start: moving[2].end.addingTimeInterval(5), duration: 5)
        #expect(Groups.rides(legs: moving, rows: gapped, stops: [stop])
            == [DateInterval(start: moving[0].start, end: moving[2].end), DateInterval(start: moving[3].start, end: moving[5].end)])
    }

    @Test func legsWithShortGapsCoveredFasterThanAWalkAreOneRide() throws {
        // The positions between a cabin's legs that never made a hop of their own: the gaps cover ground fast.
        let (rows, legs, keys) = try ride(pace: 6, gap: 20)
        let rides = Groups.rides(legs: legs, rows: rows)
        #expect(rides == [DateInterval(start: legs[0].start, end: legs[5].end)])
        let layout = folded(rows, legs, rides: rides)
        #expect(layout.rows[.move(hop: "leg0")] == 1...5)
        #expect(Set(layout.folded.keys) == Set(keys.dropFirst()) && Set(layout.folded.values) == ["leg0"])
        #expect(layout.head[0] == .place(row: 0) && layout.head[6] == .place(row: 6))
    }

    @Test func aDescentWhoseShortMovesMadeNoHopsIsOneRideUpToTheSlowArrival() throws {
        // Seconds from the ride's start and metres along one meridian: legs that meet, a one-second leg that
        // jumps, short gaps covered fast (10, 4 and 33 s), then a slow 17 s at the arrival before a long drive.
        let leave = at(16)
        let marks: [(start: TimeInterval, end: TimeInterval, from: Double, to: Double)] = [
            (0, 85, 0, 500), (85, 146, 500, 668), (146, 147, 668, 837),
            (157, 178, 942, 1_069), (182, 198, 1_103, 1_212), (231, 249, 1_424, 1_534), (249, 614, 1_534, 3_446),
            (631, 1_881, 3_471, 10_859),
        ]
        func place(_ meters: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 10 + meters / 111_195, longitude: 20) }
        func area(_ second: TimeInterval, heading: Bool = false) -> Groups.Row {
            var row = Groups.Row(start: leave + second, end: leave + second, isPhotos: true, place: "area:on-the-way", heading: heading)
            row.isArea = true
            return row
        }
        // The stop it leaves, a photo at every leg's end and in each gap, the slow minute at the arrival, and
        // where the drive arrives.
        var rows = [Groups.Row(start: leave - 600, end: leave, isPhotos: true, place: "stop", heading: true)]
        rows += [85, 146, 147, 152, 157, 178, 180, 182, 198, 215, 231, 249].enumerated().map { area(TimeInterval($1), heading: $0 == 0) }
        rows += [614, 622, 631].enumerated().map { area(TimeInterval($1), heading: $0 == 0) }
        rows.append(Groups.Row(start: leave + 1_881, end: leave + 2_400, isPhotos: true, place: "arrival", heading: true))
        let hops = marks.enumerated().map { (key: "leg\($0)", start: leave + $1.start, end: leave + $1.end) }
        let placed = RecallHopPlacement.place(hops, groups: rows.enumerated().map { (index: $0.offset, start: $0.element.start, end: $0.element.end) },
                                              day: DateInterval(start: at(0), duration: 86_400), id: \.key, start: \.start, end: \.end)
        let legs = try placed.before.flatMap { index, run in
            try run.placed.map { hop, from in
                let mark = marks[Int(hop.key.dropFirst(3))!]
                return (key: hop.key, leg: Groups.Leg(start: hop.start, end: hop.end, before: index, from: from,
                                                      departs: try place(mark.from), arrives: try place(mark.to)))
            }
        } + (placed.after?.placed ?? []).map { hop, from in
            let mark = marks[Int(hop.key.dropFirst(3))!]
            return (key: hop.key, leg: Groups.Leg(start: hop.start, end: hop.end, before: nil, from: from,
                                                  departs: try place(mark.from), arrives: try place(mark.to)))
        }
        #expect(legs.count == marks.count)
        // The seven legs down are one ride; the drive after the slow arrival is not in it.
        let rides = Groups.rides(legs: legs.map(\.leg), rows: rows)
        #expect(rides == [DateInterval(start: leave, end: leave + 614)])
        let layout = Groups.layout(rows: rows, hops: legs.map { key, leg in
            let run = Groups.run(over: leg.start, leg.end, in: rides)
            return Groups.Hop(key: key, start: leg.start, end: leg.end, before: leg.before, from: leg.from, reach: run, rides: run != nil)
        })
        // One line holds the photos taken on the way down, those in the gaps too; the stop it leaves stays a place.
        let lead = layout.rows[.move(hop: "leg0")]
        #expect(lead?.lowerBound == 1 && lead.map { $0.contains(4) && $0.contains(7) && $0.contains(10) } == true)
        #expect(Set(layout.folded.keys) == Set((1...6).map { "leg\($0)" }))
        #expect(layout.head[0] == .place(row: 0) && layout.folded["leg7"] == nil)
    }

    @Test func aWalkWithPausesForPhotosStaysPlaces() throws {
        // At a walk's pace, standing still for each photo, or with a pause whose position jumps.
        let (rows, legs, _) = try ride(pace: 1.4, gap: 20, still: true)
        #expect(Groups.rides(legs: legs, rows: rows).isEmpty)
        let (walked, strolled, _) = try ride(pace: 1.4, gap: 20)
        #expect(Groups.rides(legs: strolled, rows: walked).isEmpty)
        var jumped = legs
        jumped[3] = Groups.Leg(start: legs[3].start, end: legs[3].end, before: legs[3].before, from: legs[3].from,
                               departs: try GeoCoordinate(latitude: legs[3].departs!.latitude + 200 / 111_195, longitude: 20), arrives: legs[3].arrives)
        #expect(Groups.rides(legs: jumped, rows: rows).isEmpty)
    }

    @Test func staysFlightsAndTheOwnersSpansAreNeverARide() throws {
        // Fast enough that the three legs after the saved stage cover a ride's least ground.
        let (rows, legs, _) = try ride(pace: 6)
        let whole = DateInterval(start: legs[0].start, end: legs[5].end)
        var stay = legs
        stay[2].moves = false
        #expect(Groups.run(over: legs[1].start, legs[3].end, in: Groups.rides(legs: stay, rows: rows)) == nil)
        var flight = legs
        flight[2].flies = true
        #expect(Groups.run(over: legs[1].start, legs[3].end, in: Groups.rides(legs: flight, rows: rows)) == nil)
        // A span the owner set takes its legs out of the app's rule.
        #expect(Groups.rides(legs: legs, rows: rows, joins: [whole]).isEmpty)
        // A saved stage over one leg in the middle (a span of the owner's) is never folded with the legs around it.
        let stage = Groups.rides(legs: legs, rows: rows, joins: [DateInterval(start: legs[2].start, end: legs[2].end)])
        #expect(Groups.run(over: legs[2].start, legs[2].end, in: stage) == nil && !stage.isEmpty)
    }

    @Test func aRidePlacedAsTheDayPlacesItsHopsHoldsItsCabinGroups() throws {
        // The stop's group runs on past the ride's start; each cabin group spans its leg's end by 15 s.
        let leave = at(16), minute: TimeInterval = 60
        func place(_ time: Date) throws -> GeoCoordinate { try GeoCoordinate(latitude: 10 + 5 * time.timeIntervalSince(leave) / 111_195, longitude: 20) }
        var rows = [Groups.Row(start: leave - 180, end: leave + 20, isPhotos: true, place: "stop", heading: true)]
        for leg in 1...5 {
            let end = leave + Double(leg) * minute
            var row = Groups.Row(start: end - 15, end: end + 15, isPhotos: true, place: "area:on-the-way", heading: leg == 1)
            row.isArea = true
            rows.append(row)
        }
        rows.append(Groups.Row(start: leave + 6 * minute, end: leave + 10 * minute, isPhotos: true, place: "arrival", heading: true))
        let hops = (0..<6).map { (key: "leg\($0)", start: leave + Double($0) * minute, end: leave + Double($0 + 1) * minute) }
        let placed = RecallHopPlacement.place(hops, groups: rows.enumerated().map { (index: $0.offset, start: $0.element.start, end: $0.element.end) },
                                              day: DateInterval(start: at(0), duration: 86_400), id: \.key, start: \.start, end: \.end)
        let legs = try placed.before.flatMap { index, run in
            try run.placed.map { hop, from in
                (key: hop.key, leg: Groups.Leg(start: hop.start, end: hop.end, before: index, from: from,
                                               departs: try place(hop.start), arrives: try place(hop.end)))
            }
        }
        #expect(legs.count == 6)
        let rides = Groups.rides(legs: legs.map(\.leg), rows: rows)
        #expect(rides == [DateInterval(start: leave, end: leave + 6 * minute)])
        let layout = Groups.layout(rows: rows, hops: legs.map { key, leg in
            let run = Groups.run(over: leg.start, leg.end, in: rides)
            return Groups.Hop(key: key, start: leg.start, end: leg.end, before: leg.before, from: leg.from, reach: run, rides: run != nil)
        })
        #expect(layout.rows[.move(hop: "leg0")] == 1...5)
        #expect(layout.head[0] == .place(row: 0) && layout.head[6] == .place(row: 6))
    }

    /// Legs with no rows between them, along one meridian: each from `start` to `end` seconds after the
    /// first one leaves, from `from` to `to` metres along it; `owner` is the owner's choice on every one.
    private func legs(_ marks: [(start: TimeInterval, end: TimeInterval, from: Double, to: Double)], owner: String? = nil) throws -> [Groups.Leg] {
        let leave = at(16)
        func place(_ meters: Double) throws -> GeoCoordinate { try GeoCoordinate(latitude: 10 + meters / 111_195, longitude: 20) }
        return try marks.map { mark in
            Groups.Leg(start: leave + mark.start, end: leave + mark.end, before: nil, owner: owner, departs: try place(mark.from), arrives: try place(mark.to))
        }
    }

    @Test func aCabinsLegsWithASlowMinuteAndAJumpAreOneRide() throws {
        // Seven legs in 614 s: a 61 s leg at 2.75 m/s, a one-second leg that jumps 168 m, gaps of 10, 4 and
        // 33 s covered fast, and a last leg of 365 s at 5.24 m/s; a little over 3 km from end to end.
        let cabin = try legs([
            (0, 85, 0, 496), (85, 146, 496, 664), (146, 147, 664, 832),
            (157, 178, 892, 1_019), (182, 198, 1_043, 1_152), (231, 249, 1_317, 1_426), (249, 614, 1_426, 3_339),
        ])
        #expect(Groups.rides(legs: cabin, rows: []) == [span(cabin[0].start, cabin[6].end)])
    }

    @Test func aLongSlowLegInFrontOfAFastOneIsNoRide() throws {
        // Twenty minutes at 1 m/s, then half an hour at 15 m/s from where it ends: the fast leg alone is no ride.
        let walked = try legs([(0, 1_200, 0, 1_200), (1_200, 3_000, 1_200, 28_200)])
        #expect(Groups.rides(legs: walked, rows: []).isEmpty)
        // The same with the long slow leg after the fast one.
        let waited = try legs([(0, 1_800, 0, 27_000), (1_800, 3_000, 27_000, 28_200)])
        #expect(Groups.rides(legs: waited, rows: []).isEmpty)
    }

    @Test func aLongSlowLegBetweenFastOnesEndsTheRideAndStartsNone() throws {
        // Ten minutes at 10 m/s, twenty at 1 m/s, then two legs of ten minutes at 10 m/s.
        let day = try legs([(0, 600, 0, 6_000), (600, 1_800, 6_000, 7_200), (1_800, 2_400, 7_200, 13_200), (2_400, 3_000, 13_200, 19_200)])
        #expect(Groups.rides(legs: day, rows: []) == [span(day[2].start, day[3].end)])
        // The two legs after it one minute each at 5 m/s, 600 m together: no ride at all.
        let short = try legs([(0, 600, 0, 6_000), (600, 1_800, 6_000, 7_200), (1_800, 1_860, 7_200, 7_500), (1_860, 1_920, 7_500, 7_800)])
        #expect(Groups.rides(legs: short, rows: []).isEmpty)
    }

    @Test func aLongSlowLegWithItsNeighboursOwnerChoiceIsStillLeftOut() throws {
        let road = TravelMode.road.rawValue
        // A drive at 30 m/s, nine hours overnight at 1 m/s and such a drive again, the owner's choice the same
        // on all three; from the first one's start to the last one's end the pace is a ride's.
        let night = try legs([(0, 1_800, 0, 54_000), (1_800, 34_200, 54_000, 86_400), (34_200, 36_000, 86_400, 140_400)], owner: road)
        #expect(Groups.rides(legs: night, rows: []).isEmpty)
        // With two fast legs after it, those two alone are the ride.
        let day = try legs([(0, 600, 0, 6_000), (600, 1_800, 6_000, 7_200), (1_800, 2_400, 7_200, 13_200), (2_400, 3_000, 13_200, 19_200)], owner: road)
        #expect(Groups.rides(legs: day, rows: []) == [span(day[2].start, day[3].end)])
    }

    @Test func fastLegsThatCoverLittleGroundAreNoRide() throws {
        // Two legs of a minute at 5 m/s, 600 m together.
        let jog = try legs([(0, 60, 0, 300), (60, 120, 300, 600)])
        #expect(Groups.rides(legs: jog, rows: []).isEmpty)
        // Two steps of position jitter, five seconds each, that end 40 m from where they started.
        let jitter = try legs([(0, 5, 0, 150), (5, 10, 150, 40)])
        #expect(Groups.rides(legs: jitter, rows: []).isEmpty)
        // At the same pace over two minutes each, 1,200 m together, they are one.
        let ride = try legs([(0, 120, 0, 600), (120, 240, 600, 1_200)])
        #expect(Groups.rides(legs: ride, rows: []) == [span(ride[0].start, ride[1].end)])
    }

    @Test func aSlowLegOfFiveMinutesOrLessStaysInsideAFastRide() throws {
        // Five minutes at 8 m/s, exactly five at 1 m/s, five at 8 m/s.
        let slowed = try legs([(0, 300, 0, 2_400), (300, 600, 2_400, 2_700), (600, 900, 2_700, 5_100)])
        #expect(Groups.rides(legs: slowed, rows: []) == [span(slowed[0].start, slowed[2].end)])
        // A minute standing nearly still between them stays inside too.
        let paused = try legs([(0, 300, 0, 2_400), (300, 360, 2_400, 2_430), (360, 660, 2_430, 4_830)])
        #expect(Groups.rides(legs: paused, rows: []) == [span(paused[0].start, paused[2].end)])
        // One second longer, the slow leg ends the ride: a single fast leg on each side is none.
        let stopped = try legs([(0, 300, 0, 2_400), (300, 601, 2_400, 2_701), (601, 901, 2_701, 5_101)])
        #expect(Groups.rides(legs: stopped, rows: []).isEmpty)
        // A long leg without both of its positions is not judged on its own pace.
        var unplaced = stopped
        unplaced[1].arrives = nil
        #expect(Groups.rides(legs: unplaced, rows: []) == [span(unplaced[0].start, unplaced[2].end)])
    }

    // MARK: The owner's joins and cuts

    /// The owner's word over `span`: a join, or a cut; a larger `order` is newer.
    private func say(_ span: DateInterval, joins: Bool = true, order: Int = 0, least: Int = 1, widens: Bool = false) -> Groups.Say {
        Groups.Say(span: span, joins: joins, order: order, least: least, widens: widens)
    }
    private func span(_ start: Date, _ end: Date) -> DateInterval { DateInterval(start: start, end: end) }
    /// The grouping as the view makes it: a leg of a run the owner joined takes the run's span, keeping the
    /// group its first leg leaves unless the run takes in photos before it, and taking the rows after the
    /// group its last leg reaches when the run takes in photos after it; any other leg its ride's.
    private func joined(_ rows: [Groups.Row], _ legs: [Groups.Leg], says: [Groups.Say]) -> Groups.Layout {
        let owned = Groups.ownerRuns(legs: legs, says: says)
        let rides = Groups.rides(legs: legs, rows: rows, joins: owned.runs.map(\.span), apart: owned.apart)
        return Groups.layout(rows: rows, hops: legs.enumerated().map { index, leg in
            if let run = owned.runs.first(where: { Groups.run(over: leg.start, leg.end, in: [$0.span]) != nil }) {
                return Groups.Hop(key: "leg\(index)", start: leg.start, end: leg.end, before: leg.before, from: leg.from, reach: run.span,
                                  rides: !run.widensStart, takesAfter: run.widensEnd)
            }
            let ride = Groups.run(over: leg.start, leg.end, in: rides)
            return Groups.Hop(key: "leg\(index)", start: leg.start, end: leg.end, before: leg.before, from: leg.from, reach: ride, rides: ride != nil)
        })
    }

    @Test func aJoinMakesLegsThatAreNoRideOneLine() throws {
        // At a walk's pace the app keeps them apart; the owner's join over all six is one line.
        let (rows, legs, keys) = try ride(pace: 1.5)
        let whole = span(legs[0].start, legs[5].end)
        let owned = Groups.ownerRuns(legs: legs, says: [say(whole)])
        #expect(owned.runs == [Groups.OwnerRun(span: whole)] && owned.apart.isEmpty)
        let layout = joined(rows, legs, says: [say(whole)])
        #expect(layout.rows[.move(hop: "leg0")] == 1...5 && Set(layout.folded.keys) == Set(keys.dropFirst()))
        // The stop it leaves, whose one photo was taken the second it left, and where it arrives stay places.
        #expect(layout.head[0] == .place(row: 0) && layout.head[6] == .place(row: 6))
        // A join of the second and third legs alone leaves the others their own lines.
        let two = Groups.ownerRuns(legs: legs, says: [say(span(legs[1].start, legs[2].end))])
        #expect(two.runs == [Groups.OwnerRun(span: span(legs[1].start, legs[2].end))])
    }

    @Test func aCutWhereTwoLegsMeetSplitsARide() throws {
        // Fast enough that each half of three legs covers a ride's least ground.
        let (rows, legs, _) = try ride(pace: 6)
        // Cut at the photo taken where the third leg ends and the fourth starts.
        let at = legs[2].end
        let owned = Groups.ownerRuns(legs: legs, says: [say(span(at, at), joins: false)])
        #expect(owned.runs.isEmpty && owned.apart == [span(legs[2].end, legs[3].start)])
        let rides = Groups.rides(legs: legs, rows: rows, apart: owned.apart)
        #expect(rides == [span(legs[0].start, legs[2].end), span(legs[3].start, legs[5].end)])
        // A cut over the ride's whole time gives every leg its own line back.
        let whole = Groups.ownerRuns(legs: legs, says: [say(span(legs[0].start, legs[5].end), joins: false)])
        #expect(Groups.rides(legs: legs, rows: rows, apart: whole.apart).isEmpty)
        let layout = joined(rows, legs, says: [say(span(legs[0].start, legs[5].end), joins: false)])
        #expect(layout.folded.isEmpty)
    }

    @Test func aJoinAnchoredOnAnEarlierPhotoTakesInOnlyTheLinesJoined() throws {
        func t(_ hour: Double, _ minute: Double) -> Date { at(hour + minute / 60) }
        // The last photo before two walks, a station stay with no photos, two rides with a photo between them.
        let photos = [(id: UUID(), time: t(8, 55)), (id: UUID(), time: t(9, 40.5)), (id: UUID(), time: t(10, 5))]
        let walk = Groups.Leg(start: t(9, 0), end: t(9, 5), before: 1), on = Groups.Leg(start: t(9, 5), end: t(9, 10), before: 1)
        let first = Groups.Leg(start: t(9, 30), end: t(9, 40), before: 1), second = Groups.Leg(start: t(9, 41), end: t(9, 50), before: 2)
        let legs = [walk, on, first, second]
        let times = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.time) })
        func says(_ joins: [RecallMoveJoin]) -> [Groups.Say] {
            RecallMoveJoin.active(joins, photoTimes: times).enumerated().map { say($1.span, joins: $1.join.kind == .join, order: $0) }
        }
        // 다음 이동과 합치기 on the first ride: anchored on the photo before the walks, it still joins the two rides alone.
        let join = try #require(RecallMoveJoin.anchored(tripID: UUID(), kind: .join, timed: photos, start: first.start, end: second.end))
        #expect(join.startPhotoID == photos[0].id)
        #expect(Groups.ownerRuns(legs: legs, says: says([join])).runs == [Groups.OwnerRun(span: span(first.start, second.end))])
        // The walks joined earlier, then 이동 나누기 over the two rides: the cut parts the rides alone.
        let walks = try #require(RecallMoveJoin.anchored(tripID: UUID(), kind: .join, timed: photos, start: walk.start, end: on.end))
        let cut = try #require(RecallMoveJoin.anchored(tripID: UUID(), kind: .apart, timed: photos, start: first.start, end: second.end))
        let parted = Groups.ownerRuns(legs: legs, says: says([walks, cut]))
        #expect(parted.runs == [Groups.OwnerRun(span: span(walk.start, on.end))])
        // The meeting at the first ride's own start is touched too; the walks' is not.
        #expect(parted.apart == [span(on.end, first.start), span(first.end, second.start)])
    }

    @Test func theNewestWordWinsWhereWordsOverlap() throws {
        let (_, legs, _) = try ride(pace: 1.5)
        let whole = span(legs[0].start, legs[5].end), cut = span(legs[2].end, legs[2].end)
        // A cut made after the join splits it in two there.
        let later = Groups.ownerRuns(legs: legs, says: [say(whole, order: 0), say(cut, joins: false, order: 1)])
        #expect(later.runs == [Groups.OwnerRun(span: span(legs[0].start, legs[2].end)), Groups.OwnerRun(span: span(legs[3].start, legs[5].end))])
        // A join made after the cut joins across it.
        let earlier = Groups.ownerRuns(legs: legs, says: [say(cut, joins: false, order: 0), say(whole, order: 1)])
        #expect(earlier.runs == [Groups.OwnerRun(span: whole)] && earlier.apart.isEmpty)
        // A newer cut wins over a ride and a route alike.
        let route = Groups.ownerRuns(legs: legs, says: [say(whole, order: Int.min, least: 2), say(cut, joins: false, order: 0)])
        #expect(route.runs.count == 2)
    }

    @Test func aRouteDrawnInOneModeOverSeveralMovesIsOneLine() throws {
        let (_, legs, _) = try ride(pace: 1.5)
        let three = span(legs[1].start, legs[3].end)
        #expect(Groups.ownerRuns(legs: legs, says: [say(three, order: Int.min, least: 2)]).runs == [Groups.OwnerRun(span: three)])
        // Over one move it joins nothing.
        #expect(Groups.ownerRuns(legs: legs, says: [say(span(legs[1].start, legs[1].end), order: Int.min, least: 2)]).runs.isEmpty)
    }

    @Test func photosPutInAMoveSitUnderItsLine() throws {
        let (base, legs, keys) = try ride(pace: 1.5)
        // The place before the move: its photos run from a quarter of an hour before it leaves to the second it does.
        var rows = base
        rows[0] = photos(15.75, 16, place: "stop", heading: true)
        let before = joined(rows, legs, says: [say(span(at(15.75), legs[5].end), widens: true)])
        #expect(before.rows[.move(hop: "leg0")] == 0...5 && Set(before.folded.keys) == Set(keys.dropFirst()))
        #expect(before.head[6] == .place(row: 6) && before.unheaded.contains(0))
        // The place after it: the move's line goes on to hold the photos taken where it arrives.
        let after = joined(rows, legs, says: [say(span(legs[0].start, rows[6].end), widens: true)])
        #expect(after.rows[.move(hop: "leg0")] == 1...6 && after.head[0] == .place(row: 0))
        // Photos beside a single move join it as well.
        let one = Groups.ownerRuns(legs: [legs[0]], says: [say(span(at(15.75), legs[0].end), widens: true)])
        #expect(one.runs == [Groups.OwnerRun(span: span(at(15.75), legs[0].end), widensStart: true)])
        // A cut made later over those photos takes them out again.
        let cut = Groups.ownerRuns(legs: legs, says: [say(span(at(15.75), legs[5].end), order: 0, widens: true),
                                                      say(span(at(15.75), legs[5].end), joins: false, order: 1)])
        #expect(cut.runs.isEmpty)
    }

    @Test func aJoinAnchoredOnAPhotoBeforeItsMovesTakesInNoPhotos() throws {
        // The moves leave half a minute after the stop's one photo, which the join is anchored on.
        let (base, legs, _) = try ride(pace: 1.5)
        var rows = base
        rows[0] = photos(16 - 30.0 / 3_600, 16 - 30.0 / 3_600, place: "stop", heading: true)
        let says = [say(span(rows[0].start, legs[5].end))]
        #expect(Groups.ownerRuns(legs: legs, says: says).runs == [Groups.OwnerRun(span: span(legs[0].start, legs[5].end))])
        let layout = joined(rows, legs, says: says)
        #expect(layout.head[0] == .place(row: 0) && layout.rows[.move(hop: "leg0")] == 1...5)
    }

    @Test func aMoveIsCutOnlyWhereTwoOfItsLegsMeet() {
        let legs = [span(at(10), at(10.1)), span(at(10.1), at(10.2)), span(at(10.25), at(10.3))]
        // Where two meet, and between two that do not.
        #expect(Groups.cuts(legs, at: at(10.1)) && Groups.cuts(legs, at: at(10.22)))
        // Not while one is under way, nor at the run's own ends.
        #expect(!Groups.cuts(legs, at: at(10.05)) && !Groups.cuts(legs, at: at(10)) && !Groups.cuts(legs, at: at(10.3)))
    }

    @Test func twoLinesJoinOnlyAcrossPhotosOnTheWay() throws {
        let (rows, _, _) = try ride(pace: 4)
        #expect(Groups.joinable(across: rows[1...5]) && Groups.joinable(across: rows[1..<1]))
        // Not across a named place, the place a ride leaves, or the owner's block.
        var owned = rows
        owned[3].isOwnerBlock = true
        #expect(!Groups.joinable(across: rows[0...2]) && !Groups.joinable(across: owned[2...4]))
    }

    @Test func aHopThatEndsInsideALaterGroupStandsInFrontOfIt() {
        struct Hop { let id: String; let start: Date; let end: Date }
        func clock(_ hour: Double, _ minute: Double) -> Date { at(hour + minute / 60) }
        // A place 19:00–19:17, the next 19:21–19:30 (a photo placed from its neighbours took it to 19:30), a
        // third 19:40–19:50. A walk inside the first place ends at 19:27, inside the second; the next hop
        // leaves the second at 19:27 for the third.
        let groups = [(index: 0, start: clock(19, 0), end: clock(19, 17)), (index: 1, start: clock(19, 21), end: clock(19, 30)),
                      (index: 2, start: clock(19, 40), end: clock(19, 50))]
        let inside = Hop(id: "inside", start: clock(19, 7), end: clock(19, 27)), onward = Hop(id: "onward", start: clock(19, 27), end: clock(19, 32))
        let day = DateInterval(start: at(0), end: at(24))
        let placed = RecallHopPlacement.place([onward, inside], groups: groups, day: day, id: \.id, start: \.start, end: \.end)
        // Each between the groups its time falls between: never two lines after the second group out of time order.
        #expect(placed.before[1]?.hops.map(\.id) == ["inside"] && placed.before[1]?.placed.first?.from == 0)
        #expect(placed.before[2]?.hops.map(\.id) == ["onward"] && placed.before[2]?.from == 1)
        #expect(placed.all.map(\.id) == ["inside", "onward"] && placed.after == nil)
        // One that ends inside the day's last group stands in front of it rather than going missing.
        let last = RecallHopPlacement.place([inside], groups: Array(groups.prefix(2)), day: day, id: \.id, start: \.start, end: \.end)
        #expect(last.before[1]?.hops.map(\.id) == ["inside"] && last.all.map(\.id) == ["inside"])
    }
}
