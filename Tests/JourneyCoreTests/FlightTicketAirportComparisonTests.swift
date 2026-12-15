import Foundation
import Testing
@testable import JourneyCore

struct FlightTicketAirportComparisonTests {
    private let iso = ISO8601DateFormatter()
    private func date(_ value: String) throws -> Date { try #require(iso.date(from: value)) }

    private func airport(_ code: String, longitude: Double) throws -> AirportPlace {
        AirportPlace(id: code, iata: code, name: "Synthetic \(code)", coordinate: try GeoCoordinate(latitude: 0, longitude: longitude),
            country: "ZZ", type: "large_airport", scheduledService: true)
    }
    private func photo(_ time: String, at airport: AirportPlace, basis: TripPhotoMoment.LocationBasis = .embedded,
                       corrected: Bool = false) throws -> TripPhotoMoment {
        TripPhotoMoment(photoID: UUID(), time: try date(time), coordinate: airport.coordinate, locationBasis: basis,
            clockRevisionID: corrected ? UUID() : nil, locationRevisionID: nil)
    }

    @Test func printedTimeAndOriginalPhotosStaySeparateAcrossLocalDays() throws {
        let from = try airport("AAA", longitude: 30), to = try airport("BBB", longitude: -75)
        let facts = try #require(FlightTicketFacts(origin: "AAA", destination: "BBB", scheduledDepartureLocal: "2026-06-15 00:30"))
        let preceding = try photo("2026-06-14T14:30:00Z", at: from)
        let latest = try photo("2026-06-14T16:45:00Z", at: from, corrected: true)
        let first = try photo("2026-06-15T03:10:00Z", at: to)
        let excluded = try photo("2026-06-14T17:00:00Z", at: from)
        let correctedLocation = try photo("2026-06-14T15:31:00Z", at: to, basis: .reviewedEstimate)
        let outsideWindow = try photo("2026-06-14T22:00:00Z", at: from)
        let other = try photo("2026-06-15T04:00:00Z", at: airport("CCC", longitude: 15))
        let comparison = try FlightTicketAirportComparison.compare(facts: facts,
            tripPeriod: DateInterval(start: date("2026-06-14T10:00:00Z"), end: date("2026-06-16T15:00:00Z")),
            photos: [other, correctedLocation, latest, excluded, first, outsideWindow, preceding], from: from, to: to,
            departureZoneID: "Pacific/Palau", destinationZoneID: "America/Santo_Domingo", excluding: [excluded.photoID])
        #expect(iso.string(from: comparison.scheduledDeparture) == "2026-06-14T15:30:00Z")
        #expect(comparison.departureCount == 2 && comparison.destinationCount == 1)
        #expect(comparison.departurePhoto?.photoID == latest.photoID && comparison.departurePhoto?.usesClockCorrection == true)
        #expect(comparison.destinationPhoto?.photoID == first.photoID)
        #expect(comparison.departurePhotoAfterSchedule && !comparison.hasReversedOrCoincidentPhotos)
        #expect(comparison.photoIntervalSeconds == 37_500)
    }

    @Test func wrongChronologyShowsPhotosButNoIntervalAndDSTDoesNotPickAnOccurrence() throws {
        let from = try airport("AAA", longitude: -84), to = try airport("BBB", longitude: -116)
        let period = try DateInterval(start: date("2026-11-01T00:00:00Z"), end: date("2026-11-03T00:00:00Z"))
        let facts = try #require(FlightTicketFacts(origin: "AAA", destination: "BBB", scheduledDepartureLocal: "2026-11-01 03:00"))
        let result = try FlightTicketAirportComparison.compare(facts: facts, tripPeriod: period,
            photos: [photo("2026-11-01T09:00:00Z", at: from), photo("2026-11-01T08:30:00Z", at: to)],
            from: from, to: to, departureZoneID: "America/Detroit", destinationZoneID: "America/Boise")
        #expect(result.departurePhoto != nil && result.destinationPhoto != nil)
        #expect(result.hasReversedOrCoincidentPhotos && result.photoIntervalSeconds == nil)
        let repeated = try #require(FlightTicketFacts(origin: "AAA", destination: "BBB", scheduledDepartureLocal: "2026-11-01 01:30"))
        #expect(throws: LibraryError.self) {
            try FlightTicketAirportComparison.compare(facts: repeated, tripPeriod: period, photos: [], from: from, to: to,
                departureZoneID: "America/Detroit", destinationZoneID: "America/Boise")
        }
    }
}
