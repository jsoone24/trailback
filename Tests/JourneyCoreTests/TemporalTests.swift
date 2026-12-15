import Testing
import Foundation
@testable import JourneyCore

struct TemporalTests {
    @Test func clockCorrectionsPreserveOriginalAndRequireTimezoneEvidence() throws {
        let metadata = makeMetadata("2026:06:14 09:00:00", offset: "+09:00")
        let time = try CameraClock.resolve(metadata, parameters: ClockParameters(offsetSeconds: 120))
        #expect(time.original == Date(timeIntervalSince1970: 1_781_395_200))
        #expect(time.corrected?.timeIntervalSince(time.original!) == 120)
        let unknown = makeMetadata("2026:06:14 09:00:00", offset: nil)
        #expect(try CameraClock.resolve(unknown).corrected == nil)
        #expect(throws: (any Error).self) { try CameraClock.resolve(unknown, parameters: ClockParameters(offsetSeconds: 1)) }
        let zoned = try CameraClock.resolve(unknown, parameters: ClockParameters(timeZoneID: "Etc/GMT-9"))
        #expect(zoned.corrected == time.original)
        #expect(zoned.original == nil)
        #expect(unknown.capturedAt == "2026:06:14 09:00:00")
    }

    @Test func daylightSavingAmbiguityAndDriftAreExplicit() throws {
        let missingHour = makeMetadata("2026:10:04 02:30:00", offset: nil)
        #expect(throws: (any Error).self) { try CameraClock.resolve(missingHour, parameters: ClockParameters(timeZoneID: "Australia/Adelaide")) }
        let repeated = makeMetadata("2026:04:05 02:30:00", offset: nil)
        let early = try CameraClock.resolve(repeated, parameters: ClockParameters(timeZoneID: "Australia/Adelaide", repeatedTime: .earlier))
        let late = try CameraClock.resolve(repeated, parameters: ClockParameters(timeZoneID: "Australia/Adelaide", repeatedTime: .later))
        #expect(late.corrected!.timeIntervalSince(early.corrected!) == 3600)
        let anchor = Date(timeIntervalSince1970: 1_781_395_200)
        let drift = try CameraClock.resolve(makeMetadata("2026:06:15 09:00:00", offset: "+09:00"), parameters: ClockParameters(offsetSeconds: -120, driftPPM: 20, anchor: anchor))
        #expect(abs(drift.corrected!.timeIntervalSince(drift.original!) - (-120 + 86_400 * 20 / 1_000_000)) < 0.001)
    }

    @Test func gpxPreservesSegmentsAndDoesNotResolveEntities() throws {
        let data = Data(Self.gpx.utf8)
        let imported = try EvidenceImporter.parse(data, kind: .gpx, title: "Synthetic track")
        #expect(imported.points.count == 3)
        #expect(imported.points[0].segmentID != imported.points[2].segmentID)
        #expect(imported.points[0].origin == .recordedTrack)
        #expect(imported.source.contentDigest.count == 64)
        #expect(imported.rawData == data)
        let malicious = Data("<!DOCTYPE gpx [<!ENTITY xxe SYSTEM 'file:///etc/passwd'>]><gpx>&xxe;</gpx>".utf8)
        #expect(throws: (any Error).self) { try EvidenceImporter.parse(malicious, kind: .gpx, title: "unsafe") }
    }

    @Test func timelineVariantsKeepDerivedEvidenceDistinct() throws {
        let locations = Data(#"{"locations":[{"timestampMs":"1781395200000","latitudeE7":100000000,"longitudeE7":200000000,"accuracy":12},{"timestampMs":"bad","latitudeE7":9999999999,"longitudeE7":0}]}"#.utf8)
        let raw = try EvidenceImporter.parse(locations, kind: .googleTimeline, title: "Location records")
        #expect(raw.points.count == 1)
        #expect(raw.points[0].origin == .reportedLocation)
        #expect(!raw.source.warnings.isEmpty)
        let semantic = Data(#"{"semanticSegments":[{"timelinePath":[{"point":"geo:10.0,20.0","time":"2026-06-14T00:00:00Z"},{"point":"geo:10.001,20.001","time":"2026-06-14T00:01:00Z"}]}]}"#.utf8)
        let derived = try EvidenceImporter.parse(semantic, kind: .googleTimeline, title: "Semantic timeline")
        #expect(derived.points.count == 2)
        #expect(derived.points.allSatisfy { $0.origin == .timelineDerived })
        #expect(throws: (any Error).self) { try EvidenceImporter.parse(Data("{}".utf8), kind: .googleTimeline, title: "Unknown schema") }
    }

    @Test func heldOutLocationInterpolationRejectsGapsAndSegmentCrossings() throws {
        let source = UUID()
        let start = TrackObservation(sourceID: source, segmentID: "a", timestamp: Date(timeIntervalSince1970: 0), coordinate: try GeoCoordinate(latitude: 0, longitude: 0), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "fixture/0")
        let end = TrackObservation(sourceID: source, segmentID: "a", timestamp: Date(timeIntervalSince1970: 120), coordinate: try GeoCoordinate(latitude: 0, longitude: 0.002), accuracyMeters: 5, origin: .recordedTrack, sourcePath: "fixture/1")
        let estimate = try #require(GeotagInterpolator.estimate(at: Date(timeIntervalSince1970: 60), points: [end, start]))
        #expect(GeoMath.distance(estimate.coordinate, try GeoCoordinate(latitude: 0, longitude: 0.001)) < 1)
        #expect(estimate.kind == .interpolated)
        #expect(estimate.evidencePointIDs.count == 2)
        #expect(GeotagInterpolator.estimate(at: Date(timeIntervalSince1970: -1), points: [start, end]) == nil)
        let otherSegment = TrackObservation(sourceID: source, segmentID: "b", timestamp: end.timestamp, coordinate: end.coordinate, accuracyMeters: nil, origin: .recordedTrack, sourcePath: "fixture/2")
        #expect(GeotagInterpolator.estimate(at: Date(timeIntervalSince1970: 60), points: [start, otherSegment]) == nil)
        #expect(GeotagInterpolator.estimate(at: Date(timeIntervalSince1970: 60), points: [start, end], maximumGap: 30) == nil)
    }

    private func makeMetadata(_ capture: String, offset: String?) -> PhotoMetadata {
        PhotoMetadata(capturedAt: capture, timezoneOffset: offset, camera: "Synthetic", lens: nil, width: 1, height: 1, orientation: 1, latitude: nil, longitude: nil)
    }
    static let gpx = """
    <?xml version="1.0"?><gpx version="1.1" creator="Journey synthetic fixture"><trk><trkseg>
    <trkpt lat="0" lon="0"><time>2026-06-14T00:00:00Z</time></trkpt>
    <trkpt lat="0" lon="0.002"><time>2026-06-14T00:02:00Z</time></trkpt>
    </trkseg><trkseg><trkpt lat="1" lon="1"><time>2026-06-14T01:00:00Z</time></trkpt></trkseg></trk></gpx>
    """
}
