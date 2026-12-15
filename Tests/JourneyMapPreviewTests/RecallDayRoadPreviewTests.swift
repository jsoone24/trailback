import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

struct RecallDayRoadPreviewTests {
    @Test @MainActor func locationClockUsesGeographicZoneEvenIfTheItineraryStillStartsAtHome() throws {
        let instant = try #require(ISO8601DateFormatter().date(from: "2026-06-25T01:00:00Z"))
        let local = RecallPhotoClockProjection.localReadings(at: instant, zoneIDs: ["Europe/Paris","Europe/Berlin","bad/zone"])
        #expect(local.count == 1 && local[0].contains("2026-06-25 03:00:00"))
        #expect(local[0].contains("Europe/Paris") && local[0].contains("Europe/Berlin"))
        #expect(RecallPhotoClockProjection.localReadings(at: instant, zoneIDs: []).isEmpty)
        #expect(RecallPhotoClockProjection.localReadings(at: instant, zoneIDs: ["Asia/Seoul"]).first?.contains("2026-06-25 10:00:00") == true)
    }

    @Test(arguments: [false, true])
    func retainsDifferentModesForOneIntervalAcrossPages(reversed: Bool) throws {
        let base = Date(timeIntervalSince1970: 10_000)
        let day = TripRecallDay(id: "local-day", number: 1, interval: DateInterval(start: base, duration: 3600))
        let local = UUID(), crossesMidnight = UUID()
        func record(_ id: UUID, _ end: Double) -> RecallRouteCoverage {
            .init(id: id, start: base, end: base.addingTimeInterval(end), kind: .gap, state: .notCalculated,
                  detail: "", availableDatasetIDs: [], proposalID: nil)
        }
        func candidate(_ movement: UUID, mode: RoadMode) throws -> RetainedRoadTrial.Result {
            let coordinates = try [GeoCoordinate(latitude: 0, longitude: 0),
                GeoCoordinate(latitude: mode == .walking ? 0.0003 : 0, longitude: 0.0005),
                GeoCoordinate(latitude: 0, longitude: 0.001)]
            let source = UUID()
            let path = NetworkPath(id: UUID(), mode: mode, waypointNodeIDs: [1,3], nodeIDs: [1,2,3], wayIDs: [1,1],
                geometry: coordinates, distanceMeters: 130, matchingCost: 130, minimumDurationUnderProfile: 60,
                minimumLegDurations: [60], feasibleUnderProfile: true, method: "synthetic", assumptions: [])
            let points = [0, 2].map { index in
                TrackObservation(sourceID: source, segmentID: "camera", timestamp: base.addingTimeInterval(index == 0 ? 0 : 600),
                    coordinate: coordinates[index], accuracyMeters: index == 0 ? 12 : nil, origin: .photoGPS, sourcePath: "")
            }
            let failed = RoadRouteProposal(id: UUID(), tripID: UUID(), analysisID: UUID(), analysisSignature: "",
                movementID: movement, datasetID: source, datasetDigest: "", mode: mode, maximumSnapDistance: 30,
                requestSignature: "", points: points, isPartial: false, options: [], unknownReason: "fixture", createdAt: base)
            return .init(id: UUID(), attribution: "fixture", licenseURL: nil, sourceTitle: "fixture", mode: mode,
                radiusMeters: 30, candidate: path, reason: nil, failed: failed, datasetID: source, datasetDigest: "")
        }
        let a = try candidate(local, mode: reversed ? .walking : .driving)
        let b = try candidate(local, mode: reversed ? .driving : .walking)
        let otherSource = try candidate(local, mode: a.mode)
        let overnight = try candidate(crossesMidnight, mode: .walking)
        let first = RetainedRoadTrial(results: [a], untestedCount: 3, unavailableSourceCount: 0)
        var preview = RecallDayRoadPreview(records: [record(local, 600),record(crossesMidnight, 3601)])
        #expect(preview.trial == nil && preview.nextOffset == 0 && preview.tried == 0)
        preview.append(first, day: day)
        #expect(preview.trial?.results.map(\.id) == first.results.map(\.id))
        let nextPage = RetainedRoadTrial(results: [otherSource, b, overnight], untestedCount: 0, unavailableSourceCount: 0)
        let cursor = preview.cursor
        func resume(_ records: [RecallRouteCoverage]) -> RecallDayRoadPreview? {
            .init(records: records, cursor: cursor, lines: preview.lines, spanning: preview.spanning,
                  tried: preview.tried, testedModes: preview.testedModes, unavailableSources: preview.unavailableSources)
        }
        #expect(resume(Array(preview.records.reversed())) == nil)
        var restored = try #require(resume(preview.records))
        #expect(restored.id == preview.id && restored.nextOffset == 1 && restored.trial == nil && restored.needsReviewReload)
        restored.append(nextPage, day: day)
        preview.append(nextPage, day: day)
        #expect(restored.lines.map(\.resultID) == preview.lines.map(\.resultID))
        #expect(restored.tried == preview.tried && restored.cursor.nextOffset == nil && restored.testedModes == preview.testedModes)
        let reopened = try #require(RecallDayRoadPreview(records: restored.records, cursor: restored.cursor,
            lines: restored.lines, spanning: restored.spanning, tried: restored.tried,
            testedModes: restored.testedModes, unavailableSources: restored.unavailableSources))
        #expect(!reopened.hasMore && reopened.id == preview.id && reopened.lines.map(\.resultID) == preview.lines.map(\.resultID))
        #expect(Set(preview.lines.map(\.mode)) == [.walking, .driving])
        #expect(preview.lines.count == 2 && Set(preview.lines.map { $0.id.movement }) == [local])
        #expect(preview.lines.first { $0.mode == b.mode }?.geometry == b.candidate?.geometry)
        #expect(preview.lines.first { $0.mode == a.mode }?.geometry == a.candidate?.geometry)
        let displayed = try #require(preview.lines.first { $0.mode == a.mode })
        #expect(displayed.attachments.map(\.point.id) == a.failed.points.map(\.id))
        #expect(displayed.attachments.first?.point.accuracyMeters == 12 && displayed.attachments.last?.point.accuracyMeters == nil)
        #expect(a.fullAttachments(start: base, end: base.addingTimeInterval(42)).isEmpty)
        let shape = try #require(a.candidate?.geometry)
        let parts = [0, 2].map { i in
            RoadTimeSupportedPortion(firstPointID: UUID(), pointRange: i...(i+1), nodeRange: i...(i+1),
                start: base.addingTimeInterval(Double(i)*100), end: base.addingTimeInterval(Double(i+1)*100),
                geometry: i == 0 ? Array(shape.prefix(2)) : Array(shape.suffix(2).reversed()), meters: 45)
        }
        let clipped = RetainedRoadTrial.Result(id: UUID(), attribution: "fixture", licenseURL: nil, sourceTitle: "fixture",
            mode: a.mode, radiusMeters: 30, candidate: nil, portions: parts, reason: "interval too short",
            failed: a.failed, datasetID: a.datasetID, datasetDigest: "")
        func page(_ rows: [RetainedRoadTrial.Result], remaining: Int) -> RetainedRoadTrial {
            .init(results: rows, untestedCount: remaining, unavailableSourceCount: 0)
        }
        var split = RecallDayRoadPreview(records: [record(local, 600)], trial: page([clipped, clipped, b], remaining: 2), day: day)
        func fromExtract(_ part: RoadTimeSupportedPortion) -> RetainedRoadTrial.Result {
            .init(id: UUID(), attribution: "fixture", licenseURL: nil, sourceTitle: "another extract", mode: a.mode,
                  radiusMeters: 30, candidate: nil, portions: [part], reason: "incomplete coverage",
                  failed: a.failed, datasetID: UUID(), datasetDigest: "fixture")
        }
        var mixed = RecallDayRoadPreview(records: [record(local, 600)], trial: page([fromExtract(parts[0])], remaining: 1), day: day)
        mixed.append(page([fromExtract(parts[1]), fromExtract(parts[0])], remaining: 0), day: day)
        #expect(mixed.lines.map(\.geometry) == parts.map(\.geometry))
        let drawn = split.lines.filter { $0.mode == a.mode }
        #expect(drawn.map(\.geometry) == parts.map(\.geometry))
        #expect(drawn.map(\.start) == parts.map(\.start) && drawn.map(\.end) == parts.map(\.end))
        #expect(Set(drawn.map(\.id)).count == 2 && drawn[0].end < drawn[1].start)
        split.append(page([a, clipped], remaining: 0), day: day)
        #expect(split.lines.count == 2 && split.lines.allSatisfy { $0.id.portion == nil })
        // The parent interval crosses midnight. Each already measured portion belongs to its own day;
        // the middle geometry straddles the boundary and cannot be split at an invented position.
        let nextDay = TripRecallDay(id: "following", number: 2, interval: .init(start: day.interval.end, duration: 3600))
        let pieces = [(3500,3600),(3590,3610),(3600,3700)].enumerated().map { i, times in
            RoadTimeSupportedPortion(firstPointID: UUID(), pointRange: i...(i+1), nodeRange: i...(i+1),
                start: base.addingTimeInterval(Double(times.0)), end: base.addingTimeInterval(Double(times.1)),
                geometry: Array(shape.prefix(2)), meters: 45)
        }
        let overnightParts = RetainedRoadTrial.Result(id: UUID(), attribution: "fixture", licenseURL: nil,
            sourceTitle: "midnight", mode: .walking, radiusMeters: 30, candidate: nil, portions: pieces,
            reason: "gaps", failed: overnight.failed, datasetID: overnight.datasetID, datasetDigest: "")
        func portions(on selected: TripRecallDay) -> [UUID?] {
            RecallDayRoadPreview(records: [record(crossesMidnight, 3700)], trial: page([overnightParts], remaining: 0),
                day: selected).lines.map { $0.id.portion }
        }
        #expect(portions(on: day) == [pieces[0].firstPointID])
        #expect(portions(on: nextDay) == [pieces[2].firstPointID])
        // A boundary-spanning trial really ran even though this day cannot draw it.
        #expect(preview.testedModes[crossesMidnight] == [.walking])
        #expect(preview.testedModes[local] == [.walking, .driving])
        let failure = RetainedRoadTrial.Result(id: UUID(), attribution: "fixture", licenseURL: nil, sourceTitle: "fixture",
            mode: a.mode, radiusMeters: 30, candidate: nil, reason: "disconnected network",
            failed: a.failed, datasetID: a.datasetID, datasetDigest: "")
        let noPath = RecallDayRoadPreview(records: [record(local, 600)], trial: .init(results: [failure], untestedCount: 0,
            unavailableSourceCount: 1), day: day)
        #expect(noPath.lines.isEmpty && noPath.testedModes[local] == [a.mode] && noPath.unavailableSources == 1)
        #expect(!preview.hasMore)
        #expect(preview.additionalReviewPages.flatMap(\.results).map(\.id) == [otherSource.id,b.id,overnight.id])
    }
}
