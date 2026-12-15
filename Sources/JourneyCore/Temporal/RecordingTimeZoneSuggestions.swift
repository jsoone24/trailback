import Foundation

/// Bounded clock hypotheses. A geographic timezone is never assumed to be the
/// camera's recording timezone, and no suggestion edits metadata automatically.
public enum RecordingTimeZoneSuggestions {
    public struct Candidate: Identifiable, Sendable {
        public let id: String
        public let parameters: ClockParameters
        public let correctedTime: Date
        public let equivalentZoneIDs: [String]
        public let usesEmbeddedOffset: Bool
        public let nearbyReferencePhotoIDs: [UUID]
        public let minimumReferenceTimeDifference: TimeInterval?

        /// Only cite the examined hypothesis when saving that exact one-photo edit.
        public func reviewReceipt(for applied: ClockParameters, photoCount: Int) -> String? {
            guard photoCount == 1, applied == parameters else { return nil }
            let source = parameters.timeZoneID ?? "원본 UTC 오프셋"
            let references = nearbyReferencePhotoIDs.map(\.uuidString).joined(separator: ", ")
            let basis = minimumReferenceTimeDifference.map { "최소 \(Int($0.rounded()))초 차이 · 기준 사진 " + references } ?? "근처의 독립 시각 단서 없음"
            return "시간대 대조 v2 · \(source) · \(ISO8601DateFormatter().string(from: correctedTime)) · \(basis) · 같은 순간 미확인"
        }
    }

    public static func candidates(photo: PhotoRecord, photos: [PhotoRecord], clockRevisions: [ClockRevision],
        proposedZoneIDs: [String], coordinate: GeoCoordinate?, trip: TravelTrip?) throws -> [Candidate] {
        try TripClockReferenceIndex(photos: photos, clockRevisions: clockRevisions, trip: trip)
            .candidates(photo: photo, proposedZoneIDs: proposedZoneIDs, coordinate: coordinate)
    }

    static func resolve(photo: PhotoRecord, proposedZoneIDs: [String], trip: TravelTrip?,
                        references: (Date) -> [(id: UUID, correctedTime: Date)]) throws -> [Candidate] {
        guard proposedZoneIDs.count <= 64 else { throw LibraryError.temporal(String(localized: "시간대 후보 범위를 확인하세요.")) }
        let zones = Array(Set(proposedZoneIDs.filter { TimeZone(identifier: $0) != nil })).sorted()
        var options: [(ClockParameters, Date, Bool, String?)] = []
        if let embedded = try? CameraClock.resolve(photo.metadata).corrected {
            options.append((.init(), embedded, true, nil))
        }
        for zone in zones {
            try Task.checkCancellation()
            for occurrence in ClockParameters.RepeatedTime.allCases {
                let parameters = ClockParameters(timeZoneID: zone, repeatedTime: occurrence)
                guard let time = try? CameraClock.resolve(photo.metadata, parameters: parameters).corrected else { continue }
                options.append((parameters, time, false, zone))
            }
        }
        let grouped = Dictionary(grouping: options, by: { $0.1 })
        var result: [Candidate] = []
        for time in grouped.keys.sorted() {
            guard let group = grouped[time], let first = group.first,
                  trip.map({ time >= $0.start.addingTimeInterval(-36 * 3600) && time <= $0.end.addingTimeInterval(36 * 3600) }) ?? true else { continue }
            let close = references(time)
            let identity = "recording-zone-hypothesis-v1:\(photo.id):\(time.timeIntervalSince1970):\(first.0.timeZoneID ?? "embedded"):\(first.0.repeatedTime.rawValue)"
            result.append(.init(id: FileDigest.sha256(Data(identity.utf8)), parameters: first.0, correctedTime: time,
                equivalentZoneIDs: Array(Set(group.compactMap { $0.3 })).sorted(), usesEmbeddedOffset: group.contains { $0.2 },
                nearbyReferencePhotoIDs: Array(close.prefix(4).map(\.id)),
                minimumReferenceTimeDifference: close.first.map { abs($0.correctedTime.timeIntervalSince(time)) }))
        }
        return result.sorted {
            let a = $0.minimumReferenceTimeDifference ?? .infinity, b = $1.minimumReferenceTimeDifference ?? .infinity
            if a != b { return a < b }
            if $0.usesEmbeddedOffset != $1.usesEmbeddedOffset { return $0.usesEmbeddedOffset }
            return $0.correctedTime < $1.correctedTime
        }
    }
}
