import Foundation
import CryptoKit

public enum EvidenceImporter {
    public static func parse(_ data: Data, kind: EvidenceKind, title: String, sourceID: UUID? = nil) throws -> ImportedEvidence {
        guard !data.isEmpty, data.count <= 64 * 1024 * 1024 else {
            throw LibraryError.temporal(String(localized: "비어 있지 않은 64MiB 이하의 위치 파일을 선택하세요. 더 큰 파일은 기간별로 나누어 가져오세요."))
        }
        let id = sourceID ?? UUID()
        let points: [TrackObservation]
        let warnings: [String]
        let intervals: [SemanticInterval]
        switch kind {
        case .gpx:
            let reader = GPXReader(sourceID: id)
            try reader.read(data)
            points = reader.points
            warnings = reader.warnings
            intervals = []
        case .googleTimeline:
            let object: Any
            do { object = try JSONSerialization.jsonObject(with: data) }
            catch { throw LibraryError.temporal(String(localized: "Google 타임라인 파일을 읽지 못했습니다. 내보내기가 끝난 JSON 파일을 선택하세요.")) }
            let parsed = try timeline(object, sourceID: id)
            let semantic = TimelineIntervals.parse(object, sourceID: id)
            points = parsed.0; intervals = semantic.intervals; warnings = parsed.1 + semantic.warnings
        case .photoLocations:
            return try PhotoLocationEvidence.parse(data, sourceID: sourceID)
        case .photoGPS:
            return try PhotoGPSEvidence.parse(data, sourceID: sourceID)
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return ImportedEvidence(source: EvidenceSource(id: id, title: title, kind: kind, contentDigest: digest,
            importedAt: Date(), pointCount: points.count, warnings: warnings), points: points.sorted { $0.timestamp < $1.timestamp }, rawData: data, intervals: intervals)
    }

    private static func timeline(_ object: Any, sourceID: UUID) throws -> ([TrackObservation], [String]) {
        let dictionary = object as? [String: Any]
        var points: [TrackObservation] = []
        var warnings: [String] = []
        func warn(_ message: String) { if warnings.count < 100 { warnings.append(message) } }
        if let records = dictionary?["locations"] as? [[String: Any]] {
            // The records are read in runs, all runs side by side, and joined in order; the warnings are
            // capped at 100 after the join, so the same ones are kept.
            let run = max(256, records.count / (RoutingTuning.workers * 4) + 1)
            let parts = ParallelWork.mapInOrder(Array(stride(from: 0, to: records.count, by: run))) { first -> ([TrackObservation], [String]) in
                var points: [TrackObservation] = [], warnings: [String] = []
                for index in first..<min(first + run, records.count) {
                    let record = records[index]
                    let lat = number(record["latitudeE7"]), lon = number(record["longitudeE7"])
                    let time: Date?
                    if let milliseconds = number(record["timestampMs"]), milliseconds.isFinite {
                        time = Date(timeIntervalSince1970: milliseconds / 1000)
                    } else { time = (record["timestamp"] as? String).flatMap(EvidenceTime.parse) }
                    guard let lat, let lon, let time,
                          let coordinate = try? GeoCoordinate(latitude: lat / 10_000_000, longitude: lon / 10_000_000) else {
                        if warnings.count < 100 { warnings.append("위치 기록 \(index + 1)번째의 좌표나 시각을 읽지 못해 건너뛰었습니다.") }
                        continue
                    }
                    let accuracy = number(record["accuracy"]).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
                    points.append(TrackObservation(sourceID: sourceID, segmentID: "timeline-locations", timestamp: time,
                        coordinate: coordinate, accuracyMeters: accuracy, origin: .reportedLocation, sourcePath: "locations[\(index)]"))
                }
                return (points, warnings)
            }
            for part in parts {
                points += part.0
                for message in part.1 { warn(message) }
            }
        } else if let segments = dictionary?["semanticSegments"] as? [[String: Any]] ?? object as? [[String: Any]] {
            guard segments.contains(where: { $0["timelinePath"] != nil || $0["visit"] != nil || $0["activity"] != nil }) else {
                throw LibraryError.temporal(String(localized: "지원하는 이동·방문 기록이 없는 타임라인입니다. 파일을 가져오지 않았습니다."))
            }
            // The segments' paths are read in runs of segments, all runs side by side, and joined in order;
            // the warnings are capped at 100 after the join, so the same ones are kept.
            let run = max(16, segments.count / (RoutingTuning.workers * 4) + 1)
            let parts = ParallelWork.mapInOrder(Array(stride(from: 0, to: segments.count, by: run))) { first -> ([TrackObservation], [String]) in
                var points: [TrackObservation] = [], warnings: [String] = []
                for segment in first..<min(first + run, segments.count) {
                    guard let path = segments[segment]["timelinePath"] as? [[String: Any]] else {
                        continue
                    }
                    for (index, entry) in path.enumerated() {
                        guard let location = entry["point"] as? String, let timeText = entry["time"] as? String,
                              let time = EvidenceTime.parse(timeText), let coordinate = coordinate(location) else {
                            if warnings.count < 100 { warnings.append("이동 기록 \(segment + 1)번째 구간의 \(index + 1)번째 지점에서 좌표나 시각을 읽지 못해 건너뛰었습니다.") }
                            continue
                        }
                        points.append(TrackObservation(sourceID: sourceID, segmentID: "semantic-\(segment)", timestamp: time,
                            coordinate: coordinate, accuracyMeters: nil, origin: .timelineDerived, sourcePath: "semanticSegments[\(segment)].timelinePath[\(index)]"))
                    }
                }
                return (points, warnings)
            }
            for part in parts {
                points += part.0
                for message in part.1 { warn(message) }
            }
            warn("타임라인 이동 경로는 서비스가 해석한 것이며 GPS 원기록이 아닙니다. 사진 위치를 자동으로 채우는 데 쓰지 않습니다.")
        } else if dictionary?["timelineObjects"] is [[String: Any]] {
            warn("이전 형식 타임라인의 장소·이동은 서비스가 해석한 것입니다. 방문·이동 구간에서 GPS 지점을 꺼내지 않습니다.")
        } else { throw LibraryError.temporal(String(localized: "Google 타임라인 내보내기 파일을 선택하세요. 위치 또는 이동 구간을 찾을 수 없습니다.")) }
        return (points, warnings)
    }

    private static func number(_ value: Any?) -> Double? {
        if let n = value as? NSNumber { return n.doubleValue }
        if let text = value as? String { return Double(text) }
        return nil
    }
    private static func coordinate(_ value: String) -> GeoCoordinate? {
        guard value.lowercased().hasPrefix("geo:") else { return nil }
        let parts = value.dropFirst(4).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]) else { return nil }
        return try? GeoCoordinate(latitude: lat, longitude: lon)
    }
}
