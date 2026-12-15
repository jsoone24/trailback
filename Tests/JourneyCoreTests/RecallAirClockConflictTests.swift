import Foundation
import Testing
@testable import JourneyCore

struct RecallAirClockConflictTests {
    @Test func flagsImpossibleIntercityIntervalsWithoutLabelingPlausibleTravel() throws {
        let start = Date(timeIntervalSince1970: 1_781_395_200)
        let trip = TravelTrip(id: UUID(), title: "Authored intercity checks", start: start,
            end: start.addingTimeInterval(3600), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [])
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
        let analysis = TripAnalysis(id: UUID(), tripRevisionID: revision.id, inputSignature: "fixture",
            generatedAt: start, algorithm: "fixture", visits: [], movements: [], photos: [],
            warnings: [], observationIDs: nil, providerIntervals: nil)
        let source = UUID()
        func detects(_ longitude: Double, _ seconds: Double) throws -> Bool {
            let points = try [(0.0, 0.0), (longitude, seconds)].map { longitude, seconds in
                TrackObservation(sourceID: source, segmentID: "authored", timestamp: start.addingTimeInterval(seconds),
                    coordinate: try GeoCoordinate(latitude: 0, longitude: longitude), accuracyMeters: 10,
                    origin: .photoGPS, sourcePath: "authored")
            }
            let workspace = TripWorkspace(revision: revision, analysis: analysis, isAnalysisStale: false,
                observations: points, photos: [], photoNeighborIDs: [:], intervals: [], isHistorical: false)
            return try !RecallAirClockConflict.detect(in: workspace).isEmpty
        }
        #expect(try detects(5, 180))
        #expect(try detects(5, 0))
        #expect(try detects(65, 60))
        #expect(try !detects(5, 1800))
        #expect(try !detects(0.01, 0))
    }
}
