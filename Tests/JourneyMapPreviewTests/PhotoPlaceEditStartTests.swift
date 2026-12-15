import Foundation
import Testing
@testable import JourneyCore
@testable import Journey

/// Where 지도에서 위치 옮기기 frames the day map, and the map type kept across launches. Synthetic coordinates only.
@MainActor
struct PhotoPlaceEditStartTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)
    private func moment(_ id: UUID = UUID(), minutes: Double?, _ latitude: Double? = nil, _ longitude: Double? = nil) throws -> TripPhotoMoment {
        let coordinate = try latitude.map { try GeoCoordinate(latitude: $0, longitude: longitude ?? 0) }
        return TripPhotoMoment(photoID: id, time: minutes.map { start.addingTimeInterval($0 * 60) }, coordinate: coordinate,
                               locationBasis: coordinate == nil ? .unknown : .embedded, clockRevisionID: nil, locationRevisionID: nil)
    }

    @Test func aPhotoWithoutAPlaceOpensBetweenThePhotosTakenAroundIt() throws {
        let lost = UUID()
        let moments = [
            try moment(minutes: 0, 40.00, 10.00),
            try moment(minutes: 50, 40.01, 10.01),
            try moment(lost, minutes: 60),
            try moment(minutes: 70, 40.02, 10.03),
            try moment(minutes: 300, 45.00, 20.00),
        ]
        let shown = PhotoPlaceEditStart.coordinates(for: lost, moments: moments, estimates: [:])
        #expect(shown.map(\.latitude) == [40.01, 40.02])
        // Nothing near 0°, 0° and no whole-world view.
        #expect(shown.allSatisfy { !$0.isNullIsland })
    }

    @Test func farApartNeighboursGiveTheOneNearerInTime() throws {
        // A flight between the two neighbours: the map opens at the nearer one, not over both continents.
        let lost = UUID()
        let moments = [try moment(minutes: 0, 40, 10), try moment(lost, minutes: 20), try moment(minutes: 600, -30, 140)]
        #expect(PhotoPlaceEditStart.coordinates(for: lost, moments: moments, estimates: [:]).map(\.latitude) == [40])
    }

    @Test func wherePhotoIsShownComesFirstAndNothingKnownGivesNoStart() throws {
        let photo = UUID(), moved = try GeoCoordinate(latitude: 41, longitude: 12)
        let moments = [try moment(photo, minutes: 0, 40, 10), try moment(minutes: 5, 42, 13)]
        #expect(PhotoPlaceEditStart.coordinates(for: photo, moments: moments, estimates: [photo: moved]) == [moved])
        #expect(PhotoPlaceEditStart.coordinates(for: photo, moments: moments, estimates: [:]).map(\.latitude) == [40])
        // A 0°, 0° fix is a missing one: the neighbour is used instead.
        let zero = UUID()
        let withZero = [try moment(zero, minutes: 0, 0, 0), try moment(minutes: 5, 42, 13)]
        #expect(PhotoPlaceEditStart.coordinates(for: zero, moments: withZero, estimates: [:]).map(\.latitude) == [42])
        // No located photo anywhere: no start, so the sheet keeps MapKit's own opening view.
        let alone = UUID()
        #expect(PhotoPlaceEditStart.coordinates(for: alone, moments: [try moment(alone, minutes: 0), try moment(minutes: 5)], estimates: [:]).isEmpty)
    }

    @Test func aPhotoWithoutATimeUsesItsPlaceInTheTripOrder() throws {
        let lost = UUID()
        let moments = [try moment(minutes: 0, 40.00, 10.00), try moment(lost, minutes: nil), try moment(minutes: 10, 40.01, 10.02)]
        #expect(PhotoPlaceEditStart.coordinates(for: lost, moments: moments, estimates: [:]).map(\.latitude) == [40.00, 40.01])
    }

    @Test func aSetAsidePhotoIsNoNeighbour() throws {
        // A received photo whose fix is somewhere unreachable is nearest in time; the map does not show
        // it there, so the sheet opens at the other neighbour, not over the far-away fix.
        let lost = UUID(), away = UUID(), hidden = UUID()
        let moments = [
            try moment(minutes: 0, 40.00, 10.00),
            try moment(lost, minutes: 30),
            try moment(away, minutes: 31, -30, 140),
            try moment(hidden, minutes: 32, -31, 141),
        ]
        #expect(PhotoPlaceEditStart.coordinates(for: lost, moments: moments, estimates: [:]).map(\.latitude) == [-30])
        #expect(PhotoPlaceEditStart.coordinates(for: lost, moments: moments, estimates: [:], excluded: [away, hidden])
            .map(\.latitude) == [40])
        // A set-aside photo itself opens at the estimate made without its fix, or around its neighbours.
        let estimate = try GeoCoordinate(latitude: 40.001, longitude: 10.001)
        #expect(PhotoPlaceEditStart.coordinates(for: away, moments: moments, estimates: [away: estimate], excluded: [away, hidden]) == [estimate])
        #expect(PhotoPlaceEditStart.coordinates(for: away, moments: moments, estimates: [:], excluded: [away, hidden]).map(\.latitude) == [40])
    }

    @Test func aPhotoOutsideTheOpenTripGetsNoStart() throws {
        // Not one of the trip's photos: no start, so the sheet keeps MapKit's own view rather than
        // framing an unrelated trip.
        let moments = [try moment(minutes: 0, 40, 10), try moment(minutes: 5, 41, 11)]
        #expect(PhotoPlaceEditStart.coordinates(for: UUID(), moments: moments, estimates: [:]).isEmpty)
    }

    @Test func theMapTypeIsKeptAcrossLaunches() throws {
        let suite = "journey.tests.satellite.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = RecallMapPresentation(preferenceKey: "map", defaults: defaults)
        #expect(!first.satellite)
        first.satellite = true
        #expect(RecallMapPresentation(preferenceKey: "map", defaults: defaults).satellite)
        // Another map's choice is its own.
        #expect(!RecallMapPresentation(preferenceKey: "other", defaults: defaults).satellite)
    }
}
