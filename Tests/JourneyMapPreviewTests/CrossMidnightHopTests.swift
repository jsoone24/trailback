#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
#if canImport(MapKit)
import MapKit
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import Journey
@testable import JourneyCore

/// A "?" hop that began the evening before: a click on it keeps the day being looked at, the day's
/// itinerary has a line for it, and its "?" takes a mode on one click that is saved, read back after
/// the library is opened again and drawn with that mode. Synthetic photos only.
@Suite(.serialized) @MainActor struct CrossMidnightHopTests {
    private static let start = Date(timeIntervalSince1970: 1_781_395_200) // 2026-06-14 00:00 UTC
    private func at(_ day: Int, _ hour: Double) -> Date { Self.start.addingTimeInterval(Double(day) * 86_400 + hour * 3_600) }
    private func days(_ count: Int) throws -> [TripRecallDay] {
        try TripRecallDay.days(for: TravelTrip(id: UUID(), title: "합성", start: Self.start,
            end: Self.start.addingTimeInterval(Double(count) * 86_400 - 1), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: []))
    }

    @Test func clickingAHopThatBeganTheDayBeforeKeepsTheShownDay() throws {
        let days = try days(3)
        // 21:00 on the first day to 10:00 on the second.
        let hop = (start: at(0, 21), end: at(1, 10))
        #expect(TripRecallDay.revealDay(start: hop.start, end: hop.end, shown: days[1], in: days)?.id == days[1].id)
        #expect(TripRecallDay.revealDay(start: hop.start, end: hop.end, shown: days[0], in: days)?.id == days[0].id)
        // The whole-trip map shows no one day: the hop opens on the day it starts on.
        #expect(TripRecallDay.revealDay(start: hop.start, end: hop.end, shown: nil, in: days)?.id == days[0].id)
        // A hop the shown day does not touch still moves to its own day.
        #expect(TripRecallDay.revealDay(start: at(2, 9), end: at(2, 10), shown: days[1], in: days)?.id == days[2].id)
        // A line drawn from before the trip or after it still opens a day: the nearer end of the trip.
        #expect(TripRecallDay.revealDay(start: at(-1, 9), end: at(-1, 10), shown: nil, in: days)?.id == days[0].id)
        #expect(TripRecallDay.revealDay(start: at(4, 9), end: at(4, 10), shown: nil, in: days)?.id == days[2].id)
        #expect(TripRecallDay.revealDay(start: at(-1, 20), end: at(0, 3), shown: nil, in: days)?.id == days[0].id)
    }

    @Test func theDayItineraryHasALineForAHopFromOrToAnotherDay() throws {
        let days = try days(3)
        struct Hop { let id: String; let start: Date; let end: Date }
        // The night's move ends 40 minutes into the second day's first group, as a move ends where its
        // positions show the new place, not where the first photo of the day was taken.
        let overnight = Hop(id: "overnight", start: at(0, 21), end: at(1, 10.66))
        let between = Hop(id: "between", start: at(1, 11), end: at(1, 11.9))
        let late = Hop(id: "late", start: at(1, 23.2), end: at(2, 8.4))
        let hops = [late, between, overnight]
        // Rows 0 and 2 are the second day's photo groups; row 1 is something else (a time zone change).
        let second = RecallHopPlacement.place(hops, groups: [(0, at(1, 10.25), at(1, 11)), (2, at(1, 12), at(1, 23.2))],
            day: days[1].interval, id: \.id, start: \.start, end: \.end)
        #expect(second.before[0]?.from == nil && second.before[0]?.hops.map(\.id) == ["overnight"])
        #expect(second.before[2]?.from == 0 && second.before[2]?.hops.map(\.id) == ["between"])
        #expect(second.after?.from == 2 && second.after?.hops.map(\.id) == ["late"])
        #expect(second.all.map(\.id) == ["overnight", "between", "late"])
        // The first day shows the night's move after its last group, once.
        let first = RecallHopPlacement.place(hops, groups: [(0, at(0, 18), at(0, 21))], day: days[0].interval,
            id: \.id, start: \.start, end: \.end)
        #expect(first.before.isEmpty && first.after?.hops.map(\.id) == ["overnight"])
        // A day with one group and a hop across each of its midnights shows both, each once.
        let lone = RecallHopPlacement.place(hops, groups: [(0, at(1, 10.25), at(1, 23.2))], day: days[1].interval,
            id: \.id, start: \.start, end: \.end)
        #expect(lone.all.map(\.id) == ["overnight", "late"])
    }

    @Test func aNightFlightFromTheDayBeforeStandsInFrontOfTheGroupItReachesAndHoldsThePhotosAboard() throws {
        let days = try days(3)
        struct Hop { let id: String; let start: Date; let end: Date }
        // Left the last located photo at 19:18 the evening before; first located photo after landing at 08:43.
        let flight = Hop(id: "flight", start: at(0, 19.3), end: at(1, 8.72))
        // Rows: photos at night before boarding (no position), two taken aboard, the time zone change on
        // landing, then the arrival's group.
        let groups = [(index: 0, start: at(1, 0.03), end: at(1, 3.1)), (index: 1, start: at(1, 5.4), end: at(1, 5.4)),
                      (index: 2, start: at(1, 7.3), end: at(1, 7.3)), (index: 4, start: at(1, 8.75), end: at(1, 18.4))]
        let placed = RecallHopPlacement.place([flight], groups: groups, day: days[1].interval, id: \.id, start: \.start, end: \.end)
        // In front of the group it reaches, not the day's first row, and leaving no group of the day (전날).
        #expect(placed.before[4]?.hops.map(\.id) == ["flight"] && placed.before[4]?.from == nil && placed.before[4]?.placed.first?.from == nil)
        #expect(placed.before[0] == nil && placed.all.map(\.id) == ["flight"])
        // So its block holds the photos taken in its time and the time zone change, its line on top.
        typealias Groups = RecallItineraryGroups
        let rows = groups.prefix(3).map { Groups.Row(start: $0.start, end: $0.end, isPhotos: true) }
            + [Groups.Row(start: at(1, 8.72), end: at(1, 8.72), isPhotos: false, isZoneChange: true),
               Groups.Row(start: at(1, 8.75), end: at(1, 18.4), isPhotos: true, place: "arrival", heading: true)]
        let layout = Groups.layout(rows: rows, hops: [Groups.Hop(key: "flight", start: flight.start, end: flight.end, before: 4, from: nil, flies: true)])
        #expect(layout.rows[.move(hop: "flight")] == 0...3 && layout.moved == ["flight": 0])
        #expect(layout.rows[.place(row: 4)] == 4...4)
        // A night move that ends inside the day's first group still stands in front of it; one that
        // reaches no group of the day stays in front of the first.
        let early = RecallHopPlacement.place([Hop(id: "night", start: at(0, 22), end: at(1, 0.5))], groups: groups, day: days[1].interval,
            id: \.id, start: \.start, end: \.end)
        #expect(early.before[0]?.hops.map(\.id) == ["night"])
        let none = RecallHopPlacement.place([Hop(id: "long", start: at(0, 22), end: at(1, 20))], groups: groups, day: days[1].interval,
            id: \.id, start: \.start, end: \.end)
        #expect(none.before[0]?.hops.map(\.id) == ["long"])
    }

    @Test func aHopToTheNextDayThatLeavesBeforeTheDaysLastGroupStillHasALineOnThisDay() throws {
        let days = try days(3)
        struct Hop { let id: String; let start: Date; let end: Date }
        // The move to the next morning starts at 23:14, before a last short group at 23:46 taken on the way.
        let toNext = Hop(id: "toNext", start: at(1, 23 + 14.0 / 60), end: at(2, 8.45))
        let groups = [(index: 0, start: at(1, 20), end: at(1, 23 + 13.0 / 60)), (index: 1, start: at(1, 23 + 46.0 / 60), end: at(1, 23 + 47.0 / 60))]
        let second = RecallHopPlacement.place([toNext], groups: groups, day: days[1].interval, id: \.id, start: \.start, end: \.end)
        // It comes after the day's last group and names the group it left, once.
        #expect(second.after?.hops.map(\.id) == ["toNext"] && second.after?.from == 0)
        #expect(second.all.map(\.id) == ["toNext"])
        // The next day still shows it in front of its first group.
        let third = RecallHopPlacement.place([toNext], groups: [(index: 0, start: at(2, 8.4), end: at(2, 9))], day: days[2].interval,
            id: \.id, start: \.start, end: \.end)
        #expect(third.before[0]?.hops.map(\.id) == ["toNext"])
    }

    @Test func aQuestionMarkThatTakesNoModeShowsItsPlaceInTheItineraryOnOneClick() {
        #expect(RecallUnknownHopMenu.click(canEdit: true) == .chooseMode)
        #expect(RecallUnknownHopMenu.click(canEdit: false) == .reveal)
        let past = "지난 버전의 여행이라 이동 수단을 고를 수 없습니다"
        #expect(RecallUnknownHopMenu.help(reason: "이유", canEdit: false, unavailable: past) == "이유 · " + past + " · 클릭해 일정에서 봅니다")
        #expect(RecallUnknownHopMenu.help(reason: "이유", canEdit: true, unavailable: nil) == "이유 · 클릭해 이동 수단을 고르고, 두 번 클릭해 일정에서 봅니다")
    }

    @Test func aFaintLinkOrAPastVersionSaysWhyItsQuestionMarkTakesNoMode() throws {
        let from = try GeoCoordinate(latitude: 0, longitude: 0), to = try GeoCoordinate(latitude: 0, longitude: 0.001)
        let link = try #require(RecallUnknownHops.badges(hops: [], links: [.init(start: at(0, 21), end: at(1, 10), from: from, to: to)],
            movements: [.init(id: UUID(), start: at(0, 21), end: at(0, 21.01))]).first)
        let connector = RecallUnknownHopMenu.target(link, request: nil, historical: false)
        #expect(connector.movementID == nil && connector.request == nil)
        #expect(link.movementID != nil)
        #expect(connector.unavailable == "이 연결은 사진 순서로만 이어져 이동 수단을 저장할 곳이 없습니다")
        #expect(!RecallUnknownHopMenu.opensMenu(editable: connector.unavailable == nil, movementID: connector.movementID, request: connector.request))
        #expect(RecallUnknownHopMenu.target(link, request: nil, historical: true).unavailable == "지난 버전의 여행이라 이동 수단을 고를 수 없습니다")
    }

    private func photo(_ folder: URL, _ name: String, time: String, longitude: Double) throws {
        let context = try #require(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.4, blue: 0.6, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
        let url = folder.appendingPathComponent(name)
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal as String: time, "OffsetTimeOriginal": "+00:00"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Synthetic camera"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E"]]
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), metadata as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func theQuestionMarkOfAnOvernightMoveTakesAModeThatIsSavedAndDrawn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("Journey-overnight-hop-" + UUID().uuidString)
        let folder = root.appendingPathComponent("Photos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // The evening's last photo and, 13 hours and some 3.3 km later, the next morning's first.
        try photo(folder, "A.jpg", time: "2026:06:14 21:00:00", longitude: 0.00002)
        try photo(folder, "B.jpg", time: "2026:06:15 10:00:00", longitude: 0.03)
        let url = root.appendingPathComponent("Test.journeylibrary")
        let session = try LibrarySession.create(at: url, title: "밤사이 이동")
        _ = try await session.reference(folder: folder, minimumAge: 0)
        let trip = try await session.saveTrip(title: "이틀", start: Self.start, end: Self.start.addingTimeInterval(2 * 86_400 - 1),
            timeZoneID: "UTC", photoIDs: try await session.snapshot().photos.map(\.id), evidenceSourceIDs: [])
        let tripID = trip.trip.id
        _ = try await session.analyzeTrip(tripID: tripID, includePhotoGPS: true)
        let plan = try await session.prepareOnlineRecallRoadRouting(tripID: tripID)
        let unrouted = try #require(plan.unrouted.first)
        #expect(unrouted.acceptsMode && !plan.requests.contains { $0.movementID == unrouted.movementID })

        let store = ArchiveStore()
        store.session = session
        store.snapshot = try await session.snapshot()
        store.selectedTripID = tripID
        store.tripWorkspace = try await session.tripWorkspace(tripID: tripID)
        store.recallMapState = try await session.recallPresentation(tripID: tripID).map
        store.appleRecallDirections.load(plan)
        let badge = try #require(store.unknownHops().table.hop(movement: unrouted.movementID))
        let days = try TripRecallDay.days(for: trip.trip)
        // Clicked on the second day's map, the hop stays on the second day.
        #expect(TripRecallDay.revealDay(start: badge.start, end: badge.end, shown: days[1], in: days)?.id == days[1].id)
        // One click opens its choices: it has no request, and its move takes the mode.
        let target = RecallUnknownHopMenu.target(badge, request: badge.requestID.flatMap(store.appleRecallDirections.request),
            historical: false)
        #expect(target.unavailable == nil && target.movementID == unrouted.movementID && target.request == nil)
        // Also while photos are taken out and the route worked out again: the choice follows the move.
        #expect(RecallUnknownHopMenu.opensMenu(editable: true, movementID: target.movementID, request: target.request))
        #expect(!RecallUnknownHopMenu.opensMenu(editable: false, movementID: target.movementID, request: target.request))

        store.chooseHopMode(.ferry, movementID: target.movementID, request: target.request)
        for _ in 0..<400 where store.hopModeHistory(movementID: unrouted.movementID)?.current != .ferry {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(store.hopModeHistory(movementID: unrouted.movementID)?.current == .ferry)
        #expect(store.ownerHopMode(movementID: target.movementID, request: nil) == .ferry)
        store.backgroundMatching.running?.cancel()

        // Opened again, the library reads the choice back and the plan draws the move as a ferry.
        let reopened = try LibrarySession.open(at: url)
        let again = try await reopened.prepareOnlineRecallRoadRouting(tripID: tripID)
        let forced = try #require(again.requests.first { $0.movementID == unrouted.movementID })
        #expect(forced.mode == .ferry && forced.humanSelectedMode && !again.unrouted.contains { $0.movementID == unrouted.movementID })
        let directions = AppleRecallDirections()
        directions.load(again)
        directions.show(pane: AppleRecallDirections.dayPane, intervals: days.map(\.interval))
        for _ in 0..<200 where directions.isRunning || directions.linesByRequest[forced.id] == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(directions.linesByRequest[forced.id]?.map(\.mode) == [.ferry])
        #expect(directions.unknownHops(coversKey: "none") { [] }.table.hop(movement: unrouted.movementID) == nil)
    }
}
