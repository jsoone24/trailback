import Foundation

/// Request-local aliases map back to the retained IDs; the model never invents catalog IDs.
struct AIPhotoCorrelationEvidence {
    let context: AIPhotoContext

    private var references: [(String, UUID)] {
        [("target", context.photoID)] +
        context.nearbyPhotos.enumerated().map { ("photo-\($0.offset + 1)", $0.element.photoID) } +
        context.observations.enumerated().map { ("track-\($0.offset + 1)", $0.element.id) }
    }

    var aliases: [String] { references.map(\.0) }

    func promptText() throws -> String {
        var rows: [[String: Any]] = [[
            "ref": "target", "kind": "대상 사진", "locationBasis": context.locationBasis.rawValue,
            "hasLocation": context.coordinate != nil
        ]]
        for (index, photo) in context.nearbyPhotos.enumerated() {
            var row: [String: Any] = ["ref": "photo-\(index + 1)", "kind": "주변 사진", "locationBasis": photo.locationBasis.rawValue]
            addComparison(to: &row, time: photo.correctedTime, coordinate: photo.coordinate)
            rows.append(row)
        }
        for (index, point) in context.observations.enumerated() {
            var row: [String: Any] = ["ref": "track-\(index + 1)", "kind": point.origin.rawValue]
            addComparison(to: &row, time: point.timestamp, coordinate: point.coordinate)
            if let accuracy = point.accuracyMeters, accuracy.isFinite { row["reportedAccuracyMeters"] = accuracy }
            rows.append(row)
        }
        let data = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    private func addComparison(to row: inout [String: Any], time: Date?, coordinate: GeoCoordinate?) {
        if let time, let target = context.correctedTime {
            let delta = time.timeIntervalSince(target)
            if delta.isFinite { row["secondsFromTarget"] = delta.rounded() }
        }
        if let coordinate, let target = context.coordinate {
            let distance = GeoMath.distance(target, coordinate)
            if distance.isFinite { row["metersFromTarget"] = distance.rounded() }
        }
    }

    func normalize(_ content: Data) throws -> Data {
        guard var object = try JSONSerialization.jsonObject(with: content) as? [String: Any],
              var hypotheses = object["hypotheses"] as? [[String: Any]], hypotheses.count <= 8 else {
            throw AIPhotoError.invalidResponse
        }
        let ids = Dictionary(uniqueKeysWithValues: references)
        for i in hypotheses.indices {
            guard let aliases = hypotheses[i]["evidenceIDs"] as? [String], (2...16).contains(aliases.count),
                  aliases.contains("target"), Set(aliases).count == aliases.count else { throw AIPhotoError.invalidResponse }
            hypotheses[i]["evidenceIDs"] = try aliases.map { ref in
                guard let id = ids[ref] else { throw AIPhotoError.invalidResponse }
                return id.uuidString
            }
        }
        object["hypotheses"] = hypotheses
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}
