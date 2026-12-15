import Foundation
import Testing
@testable import JourneyCore

/// The 사진 strip's offer for one gap, worked out from made-up ids and times: no owner data.
struct TripGapPhotosTests {
    static let start = Date(timeIntervalSince1970: 1_781_434_800)
    static func time(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }
    static let window = DateInterval(start: time(60), end: time(120))

    @Test func takenOutPhotosNearTheGapComeFirstNearestFirstThenLibraryPhotosInsideItInOrder() {
        let inside = UUID(), early = UUID(), nearOut = UUID(), farOut = UUID(), insideOut = UUID(), later = UUID()
        let times = [inside: Self.time(90), early: Self.time(70), nearOut: Self.time(150), farOut: Self.time(400),
                     insideOut: Self.time(100), later: Self.time(110)]
        let found = TripGapPhotos.candidates(times: times, members: [], takenOut: [nearOut, farOut, insideOut], elsewhere: [],
                                             window: Self.window)
        #expect(found.map(\.id) == [insideOut, nearOut, early, inside, later])
        #expect(found.prefix(2).allSatisfy { $0.origin == .takenOut })
        #expect(found.dropFirst(2).allSatisfy { $0.origin == .library })
    }

    @Test func photosOfTheTripOrOfAnotherTripAndLibraryPhotosOutsideTheGapAreNotOffered() {
        let member = UUID(), other = UUID(), before = UUID(), edge = UUID()
        let times = [member: Self.time(90), other: Self.time(95), before: Self.time(30), edge: Self.time(60)]
        let found = TripGapPhotos.candidates(times: times, members: [member], takenOut: [], elsewhere: [other], window: Self.window)
        #expect(found.isEmpty)
    }

    @Test func theOfferIsCappedAndAnEmptyGapOffersNothing() {
        var times: [UUID: Date] = [:]
        for minute in 61..<119 { times[UUID()] = Self.time(Double(minute)) }
        #expect(TripGapPhotos.candidates(times: times, members: [], takenOut: [], elsewhere: [], window: Self.window, limit: 10).count == 10)
        #expect(TripGapPhotos.candidates(times: [:], members: [], takenOut: [], elsewhere: [], window: Self.window).isEmpty)
    }

    @Test func aPhotoStandsInTheGapOnlyStrictlyBetweenItsNeighbours() {
        #expect(TripGapPhotos.standsInGap(Self.time(90), after: Self.time(60), before: Self.time(120)))
        #expect(!TripGapPhotos.standsInGap(Self.time(60), after: Self.time(60), before: Self.time(120)))
        #expect(!TripGapPhotos.standsInGap(Self.time(150), after: Self.time(60), before: Self.time(120)))
        #expect(TripGapPhotos.standsInGap(Self.time(10), after: nil, before: Self.time(120)))
        #expect(!TripGapPhotos.standsInGap(nil, after: nil, before: nil))
    }
}
