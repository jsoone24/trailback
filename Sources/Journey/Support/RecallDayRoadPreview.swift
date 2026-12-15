import Foundation
import JourneyCore
import MapKit

struct RecallDayRoadPreview: Identifiable {
    struct Line: Identifiable {
        struct ID: Hashable {
            let movement: UUID
            let mode: RoadMode
            var portion: UUID? = nil
        }
        let id: ID
        let dayNumber: Int
        let dayID: String
        let start: Date
        let end: Date
        let mode: RoadMode
        let pace: RoadPaceEvidence?
        let meters: Double
        let source: String
        let geometry: [GeoCoordinate]
        let points: [CLLocationCoordinate2D]
        var spansDays = false
        var dayLabel: String { spansDays ? String(localized: "여러 일차") : String(localized: "\(String(describing: dayNumber))일차") }
        var resultID: UUID? = nil
        var attachments: [RoadPortionAttachment] = []
    }

    let id: UUID
    struct Cursor {
        let id: UUID, recordIDs: [UUID], groupStart: Int, nextOffset: Int?
    }
    var cursor: Cursor {
        Cursor(id: id, recordIDs: records.map(\.id), groupStart: groupStart, nextOffset: nextOffset)
    }
    private(set) var needsReviewReload = false
    let records: [RecallRouteCoverage]
    private(set) var trial: RetainedRoadTrial?
    // Reopen comparison with already calculated candidates, including different sources.
    // Keep only a bounded prefix for the first review group; the sheet can page beyond it.
    private(set) var additionalReviewPages: [RetainedRoadTrial] = []
    private var reviewResultCount = 0
    private(set) var lines: [Line] = []
    private(set) var spanning: [Line] = []
    private(set) var groupStart = 0
    private(set) var nextOffset: Int? = 0
    private(set) var tried = 0
    // Keep a small receipt even for trials which produced no polyline.
    private(set) var testedModes: [UUID: Set<RoadMode>] = [:]
    private(set) var unavailableSources = 0
    var hasMore: Bool { nextOffset != nil }
    var nextIDs: Set<UUID> { Set(records.dropFirst(groupStart).prefix(32).map(\.id)) }

    init(records: [RecallRouteCoverage]) {
        self.id = UUID()
        self.records = records
    }

    init?(records: [RecallRouteCoverage], cursor: Cursor, lines: [Line], spanning: [Line],
          tried: Int, testedModes: [UUID: Set<RoadMode>], unavailableSources: Int) {
        guard records.map(\.id) == cursor.recordIDs else { return nil }
        self.id = cursor.id; self.records = records
        self.groupStart = cursor.groupStart; self.nextOffset = cursor.nextOffset
        self.lines = lines; self.spanning = spanning; self.tried = tried
        self.testedModes = testedModes; self.unavailableSources = unavailableSources
        self.needsReviewReload = true
    }

    init(records: [RecallRouteCoverage], trial: RetainedRoadTrial, day: TripRecallDay) {
        self.init(records: records)
        append(trial, day: day)
    }

    mutating func append(_ page: RetainedRoadTrial, day: TripRecallDay) {
        guard let offset = nextOffset else { return }
        if groupStart == 0, offset == 0 {
            trial = page
            reviewResultCount = page.results.count
        } else if groupStart == 0, offset == reviewResultCount, reviewResultCount + page.results.count <= 64 {
            additionalReviewPages.append(page)
            reviewResultCount += page.results.count
        }
        let localRecords = Dictionary(uniqueKeysWithValues: records.filter {
            day.overlaps(start: $0.start, end: $0.end)
        }.map { ($0.id, $0) })
        let requestedIDs = Set(records.map(\.id))
        unavailableSources = max(unavailableSources, page.unavailableSourceCount)
        for result in page.results {
            guard requestedIDs.contains(result.movementID) else { continue }
            testedModes[result.movementID, default: []].insert(result.mode)
            guard let interval = localRecords[result.movementID] else { continue }
            let fullID = Line.ID(movement: result.movementID, mode: result.mode)
            guard !lines.contains(where: { $0.id == fullID }) else { continue }
            let credit = [ArchiveText.datasetTitle(result.sourceTitle), result.attribution, result.licenseURL].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            func line(_ id: Line.ID, _ start: Date, _ end: Date, _ meters: Double, _ geometry: [GeoCoordinate], pace: RoadPaceEvidence?, attachments: [RoadPortionAttachment]) -> Line {
                let coordinates = geometry.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
                return .init(id: id, dayNumber: day.number, dayID: day.id, start: start, end: end, mode: result.mode,
                             pace: pace,
                             meters: meters, source: credit, geometry: geometry, points: coordinates, resultID: result.id, attachments: attachments)
            }
            if let path = result.candidate, path.geometry.count >= 2, day.contains(interval.start), interval.end <= day.interval.end {
                lines.removeAll { $0.id.movement == fullID.movement && $0.mode == fullID.mode }
                lines.append(line(fullID, interval.start, interval.end, path.distanceMeters, path.geometry, pace: result.pace, attachments: result.fullAttachments(start: interval.start, end: interval.end)))
            } else {
                // Own the full geometry only once. A day filter must cover its whole interval to draw it.
                if let path = result.candidate, path.geometry.count >= 2, day.contains(interval.start),
                   interval.end > day.interval.end, !spanning.contains(where: { $0.id == fullID }) {
                    var full = line(fullID, interval.start, interval.end, path.distanceMeters, path.geometry, pace: result.pace,
                                    attachments: result.fullAttachments(start: interval.start, end: interval.end))
                    full.spansDays = true
                    spanning.append(full)
                }
                let parts = result.withinDayPortions(day, start: interval.start, end: interval.end)
                for part in parts where part.start >= interval.start && part.end <= interval.end &&
                    day.contains(part.start) && part.end <= day.interval.end && part.geometry.count >= 2 {
                    // A different extract can cover the far side of the gap. Keep
                    // separate polylines, never stitch or stack competing intervals.
                    guard part.start < part.end, !lines.contains(where: {
                        $0.id.movement == fullID.movement && $0.mode == fullID.mode &&
                        ($0.id.portion == part.firstPointID || ($0.start < part.end && part.start < $0.end))
                    }) else { continue }
                    lines.append(line(.init(movement: fullID.movement, mode: fullID.mode, portion: part.firstPointID),
                                      part.start, part.end, part.meters, part.geometry, pace: part.pace, attachments: result.attachments(for: part)))
                }
            }
        }
        // Keep dots above long dashes when the two options share a street; sort on page arrival, not on camera movement.
        lines.sort { ($0.mode.rawValue, $0.start, $0.id.movement.uuidString) < ($1.mode.rawValue, $1.start, $1.id.movement.uuidString) }
        tried += page.results.count
        if page.untestedCount > 0, !page.results.isEmpty {
            nextOffset = offset + page.results.count
        } else {
            groupStart += 32
            nextOffset = groupStart < records.count ? 0 : nil
        }
    }
}
