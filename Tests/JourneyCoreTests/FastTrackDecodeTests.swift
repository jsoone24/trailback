import Foundation
import Testing
@testable import JourneyCore

/// The hand-written reader gives the values `JSONDecoder` gives, and declines (nil) what it does not recognise.
struct FastTrackDecodeTests {
    private func sample(_ count: Int) throws -> [TrackObservation] {
        var state: UInt64 = 7
        func next() -> Double { state = state &* 6364136223846793005 &+ 1442695040888963407; return Double(state >> 11) / Double(1 << 53) }
        let origins: [TrackObservation.Origin] = [.recordedTrack, .reportedLocation, .photoGPS, .automaticPhotoPlace]
        return try (0..<count).map { i in
            try TrackObservation(sourceID: UUID(), segmentID: i % 3 == 0 ? "a/b \"q\"\\" : "seg \(i)",
                timestamp: Date(timeIntervalSinceReferenceDate: 7e8 + next() * 1e6),
                coordinate: GeoCoordinate(latitude: -80 + next() * 160, longitude: -170 + next() * 340),
                accuracyMeters: i % 2 == 0 ? nil : next() * 50, origin: origins[i % 4],
                sourcePath: i % 5 == 0 ? "dir/한글 \(i)\n.gpx" : "p/\(i).gpx")
        }
    }

    @Test func rowsReadEqualToJSONDecoder() throws {
        let points = try sample(500)
        let encoder = JSONEncoder()
        for point in points {
            let row = try encoder.encode(point)
            #expect(FastJSONReader.observation(from: row) == (try JSONDecoder().decode(TrackObservation.self, from: row)))
        }
        // Pretty-printed and sorted keys: other key order and whitespace.
        let pretty = JSONEncoder(); pretty.outputFormatting = [.prettyPrinted, .sortedKeys]
        for point in points.prefix(50) {
            let row = try pretty.encode(point)
            #expect(FastJSONReader.observation(from: row) == point)
        }
    }

    @Test func arrayUnderAKeyAmongOthers() throws {
        struct Holder: Codable { var before: [Double]; var points: [TrackObservation]; var after: String? }
        let points = try sample(300)
        let row = try JSONEncoder().encode(Holder(before: [1, 2.5], points: points, after: "x{\"y\"}"))
        #expect(FastJSONReader.observations(forKey: "points", in: row) == points)
        #expect(try JSONDecoder().decode(Holder.self, from: row).points == points)
        #expect(FastJSONReader.observations(forKey: "other", in: row) == nil)
    }

    @Test func unfamiliarInputFallsBack() throws {
        let one = try JSONEncoder().encode(sample(1)[0])
        var text = String(decoding: one, as: UTF8.self)
        #expect(FastJSONReader.observation(from: Data(text.replacingOccurrences(of: "\"origin\"", with: "\"extra\":1,\"origin\"").utf8)) == nil)
        text = text.replacingOccurrences(of: "\"segmentID\":\"", with: "\"segmentID\":\"\\u0041")
        #expect(FastJSONReader.observation(from: Data(text.utf8)) == nil)
        #expect(FastJSONReader.observation(from: Data("{".utf8)) == nil)
        #expect(FastJSONReader.observation(from: Data(String(decoding: one, as: UTF8.self).dropLast().utf8)) == nil)
    }
}
