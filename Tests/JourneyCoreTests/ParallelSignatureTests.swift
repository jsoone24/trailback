import Foundation
import Testing
@testable import JourneyCore

struct ParallelSignatureTests {
    /// The signature written piece by piece on several threads is the plain encoder's digest.
    @Test func piecewiseSignatureEqualsThePlainOne() throws {
        let source = UUID()
        let start = TripTests.start
        let points = try (0..<230).map { (index: Int) throws -> TrackObservation in
            let time = start.addingTimeInterval(Double(index) * 60)
            let place = try GeoCoordinate(latitude: Double(index) * 0.001, longitude: 0.002 * Double(index % 7))
            let accuracy: Double? = index % 2 == 0 ? nil : 5
            return TrackObservation(sourceID: source, segmentID: "s\(index % 3)", timestamp: time, coordinate: place, accuracyMeters: accuracy,
                origin: .recordedTrack, sourcePath: "fixture/\(index) \"q\"/é")
        }
        let trip = TravelTrip(id: UUID(), title: "Fixture \"x\"/y", start: start, end: start.addingTimeInterval(7200), timeZoneID: "UTC", photoIDs: [], evidenceSourceIDs: [source])
        let revision = TripRevision(id: UUID(), trip: trip, createdAt: start, supersedesID: nil)
        for slice in [0, 1, 49, 50, 51, 230] {
            let some = Array(points.prefix(slice))
            let plain = try TripAnalyzer.signature(revision: revision, points: some, photos: [])
            for (width, piece) in [(1, 50), (2, 50), (4, 7), (3, 1_500)] {
                #expect(try TripAnalyzer.parallelSignature(revision: revision, points: some, photos: [], coincident: nil, width: width, pieceSize: piece) == plain)
            }
            let withEmptyCoincident = try TripAnalyzer.signature(revision: revision, points: some, photos: [], coincident: [])
            #expect(try TripAnalyzer.parallelSignature(revision: revision, points: some, photos: [], coincident: [], width: 3, pieceSize: 20) == withEmptyCoincident)
        }
    }
}
