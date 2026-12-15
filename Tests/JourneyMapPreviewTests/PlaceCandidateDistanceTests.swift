import Testing
@testable import Journey
@testable import JourneyCore

struct PlaceCandidateDistanceTests {
    private func candidate(_ name: String, _ lat: Double, _ lon: Double) throws -> RecallPlaceStopCandidate {
        RecallPlaceStopCandidate(id: "\(name)\(lat)", name: name, detail: "장소", coordinate: try GeoCoordinate(latitude: lat, longitude: lon),
                                 kind: .place, source: .mapPoint, origin: .offline)
    }

    @Test func aNameAcrossTheCountryComesAfterTheOnesNearbyAndEveryRowSaysHowFar() throws {
        let here = try GeoCoordinate(latitude: 10.05, longitude: 20.05)
        let found = ArchiveStore.nearFirst([try candidate("Ardenvale Gate", 13.0, 17.7), try candidate("Ardenvale Square", 10.051, 20.051)], around: here)
        #expect(found.map(\.name) == ["Ardenvale Square", "Ardenvale Gate"])
        #expect(found[0].detail.hasSuffix("m"))
        #expect(found[1].detail.hasSuffix("km"))
    }

    @Test func aRowKeepsTheOriginalNameItCameWith() throws {
        let here = try GeoCoordinate(latitude: 10.05, longitude: 20.05)
        var paired = try candidate("토르미에 광장", 10.051, 20.051)
        paired.original = "Plaza Tormié"
        let found = ArchiveStore.nearFirst([try candidate("누벨란 다리", 13.0, 17.7), paired], around: here)
        #expect(found.map(\.name) == ["토르미에 광장", "누벨란 다리"])
        #expect(found.map(\.original) == ["Plaza Tormié", nil])
    }

    @Test func theSamePlaceFoundTwiceShowsOnce() throws {
        let here = try GeoCoordinate(latitude: 10.05, longitude: 20.05)
        let found = ArchiveStore.nearFirst([try candidate("Linden Row", 10.0500, 20.0500), try candidate("linden row", 10.0501, 20.0501)], around: here)
        #expect(found.count == 1)
    }
}
