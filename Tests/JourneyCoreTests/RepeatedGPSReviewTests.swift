import Foundation
import Testing
@testable import JourneyCore

struct RepeatedGPSReviewTests {
    @Test func onlyBracketsConflictedRepeatedGPSWithCoherentOtherCamera() async throws {
        for coherent in [true, false] {
            let fixture = try ArchiveFixture()
            defer { fixture.clean() }
            let maker = PhotoGPSEvidenceTests()
            _ = try maker.photo(fixture, "Before.jpg", time: "2026:06:14 00:00:00", coordinate: (0.5, 0), camera: "Other")
            for n in 1...3 {
                _ = try maker.photo(fixture, "Repeat\(n).jpg", time: "2026:06:14 00:0\(n):00",
                    coordinate: (0.5, 5), camera: "Repeated")
            }
            _ = try maker.photo(fixture, "After.jpg", time: "2026:06:14 00:04:00",
                coordinate: (0.5, coherent ? 0.0005 : 0.01), camera: "Other")
            let (library, trip) = try await maker.trip(fixture)
            _ = try await library.analyzeTrip(tripID: trip.trip.id, photoEvidence: .exifGPSAndCorrections)
            let records = try await library.snapshot().photos
            let affected = Set(records.filter { ["Repeat1.jpg", "Repeat3.jpg"].contains($0.filename) }.map(\.id))
            let references = Set(records.filter { ["Before.jpg", "After.jpg"].contains($0.filename) }.map(\.id))
            let db = fixture.library.appendingPathComponent("Archive.sqlite")
            let before = try Data(contentsOf: db)
            let suggestions = try await library.photoMetadataSuggestions(tripID: trip.trip.id)
            // One camera repeats a position 555 km from where the other camera is, before and after.
            // Reading the cameras together, each repeated photo is offered the other camera's place,
            // whether that camera stood still (coherent) or moved about a kilometre in between.
            let repeated = Set(records.filter { $0.filename.hasPrefix("Repeat") }.map(\.id))
            #expect(affected.isSubset(of: repeated))
            let found = suggestions.filter { repeated.contains($0.target.photoID) }
            #expect(found.count == 3)
            #expect(found.allSatisfy { $0.issue == .suspectLocation && $0.method == "frozen-fix-fusion-v1" &&
                Set($0.references.map(\.photoID)) == references && $0.proposedCoordinate != nil })
            #expect(found.allSatisfy { ($0.radiusMeters ?? 0) >= (coherent ? 100 : 500) })
            for suggestion in found {
                #expect(try await library.photoMetadataReviewTarget(tripID: trip.trip.id,
                    photoID: suggestion.target.photoID) == suggestion)
            }
            #expect(try Data(contentsOf: db) == before)
        }
    }
}
