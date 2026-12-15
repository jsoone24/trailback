import Foundation

enum TimelineIntervals {
    static func parse(_ object: Any, sourceID: UUID) -> (intervals: [SemanticInterval], warnings: [String]) {
        let root = object as? [String: Any]
        var parts: [Part] = []
        if let legacy = root?["timelineObjects"] as? [[String: Any]] {
            parts += inRuns(legacy.count) { index, part in
                let record = legacy[index]
                for (key, kind) in [("placeVisit", SemanticInterval.Kind.visit), ("activitySegment", .activity)] {
                    guard let body = record[key] as? [String: Any] else { continue }
                    let duration = body["duration"] as? [String: Any] ?? [:]
                    let location = body["location"] as? [String: Any] ?? [:]
                    let origin = body["startLocation"] as? [String: Any] ?? location
                    let end = body["endLocation"] as? [String: Any] ?? [:]
                    part.append(kind: kind, start: time(duration, prefix: "start"), end: time(duration, prefix: "end"),
                        coordinate: coordinate(origin), finish: coordinate(end), label: location["name"] as? String,
                        type: body["activityType"] as? String ?? body["visitType"] as? String,
                        probability: body["confidence"], path: "timelineObjects[\(index)].\(key)", sourceID: sourceID)
                }
            }
        }
        if let segments = root?["semanticSegments"] as? [[String: Any]] ?? object as? [[String: Any]] {
            parts += inRuns(segments.count) { index, part in
                let record = segments[index]
                for (key, kind) in [("visit", SemanticInterval.Kind.visit), ("activity", .activity)] {
                    guard let body = record[key] as? [String: Any] else { continue }
                    let top = body["topCandidate"] as? [String: Any] ?? [:]
                    let location = top["placeLocation"] as? [String: Any] ?? [:]
                    let origin = body["start"] as? [String: Any] ?? location
                    let end = body["end"] as? [String: Any] ?? [:]
                    part.append(kind: kind, start: (record["startTime"] as? String).flatMap(EvidenceTime.parse), end: (record["endTime"] as? String).flatMap(EvidenceTime.parse),
                        coordinate: coordinate(origin), finish: coordinate(end), label: top["name"] as? String,
                        type: top["semanticType"] as? String ?? top["type"] as? String,
                        probability: top["probability"], path: "semanticSegments[\(index)].\(key)", sourceID: sourceID)
                }
            }
        }
        let intervals = parts.flatMap(\.intervals)
        // Capped after the join, so the same first 100 are kept as when they were met one at a time.
        var warnings = Array(parts.flatMap(\.warnings).prefix(100))
        if !intervals.isEmpty { warnings.append("\(intervals.count) provider visit/activity interpretations extracted separately. They do not establish GPS observations, confirmed visits or traveled routes.") }
        return (intervals, warnings)
    }

    /// The intervals and warnings of one run of records, in the records' order.
    private struct Part {
        var intervals: [SemanticInterval] = []
        var warnings: [String] = []
        mutating func append(kind: SemanticInterval.Kind, start: Date?, end: Date?, coordinate: GeoCoordinate?, finish: GeoCoordinate?, label: String?,
                             type: String?, probability: Any?, path: String, sourceID: UUID) {
            guard let start, let end, end >= start else {
                if warnings.count < 100 { warnings.append("\(path): unsupported, missing or reversed interval times; retained only in raw source.") }
                return
            }
            let rawProbability = (probability as? String) ?? (probability as? NSNumber)?.stringValue
            intervals.append(SemanticInterval(id: UUID(), sourceID: sourceID, sourcePath: path, kind: kind, start: start, end: end,
                startCoordinate: coordinate, endCoordinate: finish, label: label, providerType: type, providerProbabilityRaw: rawProbability))
        }
    }

    /// `read` of the records `0..<count`: the records are read in runs, all runs side by side, and the
    /// runs' parts are given back in order. Width 1 reads them one at a time, as before.
    private static func inRuns(_ count: Int, _ read: (Int, inout Part) -> Void) -> [Part] {
        let run = max(64, count / (RoutingTuning.workers * 4) + 1)
        return ParallelWork.mapInOrder(Array(stride(from: 0, to: count, by: run))) { first -> Part in
            var part = Part()
            for index in first..<min(first + run, count) { read(index, &part) }
            return part
        }
    }

    private static func time(_ dictionary: [String: Any], prefix: String) -> Date? {
        if let iso = dictionary[prefix + "Timestamp"] as? String, let date = EvidenceTime.parse(iso) { return date }
        guard let milliseconds = number(dictionary[prefix + "TimestampMs"]), milliseconds.isFinite else { return nil }
        return Date(timeIntervalSince1970: milliseconds / 1000)
    }
    private static func coordinate(_ object: [String: Any]) -> GeoCoordinate? {
        if let lat = number(object["latitudeE7"]), let lon = number(object["longitudeE7"]) {
            return try? GeoCoordinate(latitude: lat / 10_000_000, longitude: lon / 10_000_000)
        }
        guard let text = object["latLng"] as? String, text.lowercased().hasPrefix("geo:") else { return nil }
        let parts = text.dropFirst(4).split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
        return try? GeoCoordinate(latitude: lat, longitude: lon)
    }
    private static func number(_ value: Any?) -> Double? {
        (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap(Double.init)
    }
}
