import Foundation

/// Declared conservative evidence selection, not a determination of actual travel.
struct PhotoTrackRouteConstraints {
    struct Selection {
        let points: [TrackObservation]
        let supportingTrackPoints: [TrackObservation]
        let unknownReason: String?
    }
    private let groups: [[TrackObservation]]
    init(observations: [TrackObservation]) throws {
        guard observations.count <= 100_000 else { throw LibraryError.temporal(String(localized: "경로 위치 기록은100,000지점까지 확인할 수 있습니다.")) }
        let tracks = observations.filter { $0.origin.isTrackEvidence }
        for point in tracks {
            guard point.timestamp.timeIntervalSince1970.isFinite,
                  point.accuracyMeters.map({ $0.isFinite && $0 >= 0 }) ?? true else {
                throw LibraryError.temporal(String(localized: "위치 기록의 시각·정확도 범위를 확인할 수 없습니다."))
            }
            _ = try GeoCoordinate(latitude:point.coordinate.latitude,longitude:point.coordinate.longitude)
        }
        groups = Dictionary(grouping:tracks) { $0.sourceID.uuidString + "/" + $0.segmentID }
            .values.map { $0.sorted(by:Self.ordered) }
            .sorted { ($0.first?.id.uuidString ?? "") < ($1.first?.id.uuidString ?? "") }
    }
    func select(photoPoints: [TrackObservation]) throws -> Selection {
        let base = photoPoints.sorted(by:Self.ordered)
        guard base.count >= 2, base.allSatisfy({ $0.origin.isPhotoEvidence }),
              let first = base.first, let last = base.last else {
            return Selection(points:base,supportingTrackPoints:[],unknownReason:nil)
        }
        func unknown(_ reason: String, evidence: [TrackObservation] = []) -> Selection {
            Selection(points:base,supportingTrackPoints:evidence,unknownReason:reason)
        }
        guard base.count <= 2000, last.timestamp > first.timestamp else {
            return unknown("사진 경로의 시각·지점 수를 확인할 수 없습니다.")
        }
        var matching: [[TrackObservation]] = []
        for group in groups {
            try Task.checkCancellation()
            let lower = bound(group,first.timestamp.addingTimeInterval(-120),after:false)
            let upper = bound(group,last.timestamp.addingTimeInterval(120),after:true)
            guard lower < upper else { continue }
            guard upper-lower <= 2000 else { return unknown("같은 시간대의 위치 기록이2,000지점을 넘어 자동으로 줄이지 않습니다. 구간을 나누어 검토하세요.") }
            let window = Array(group[lower..<upper])
            // One exact sample already represented by a reviewed photo position confirms that
            // anchor; it is not an incomplete journey trace. Retain it for raw-source verification.
            if groups.count == 1, window.count == 1, let sample = window.first,
               (sample.accuracyMeters ?? 0) <= 200,
               base.contains(where:{ $0.origin == .reviewedPhotoLocation && $0.timestamp == sample.timestamp && GeoMath.distance($0.coordinate,sample.coordinate) <= 1 }) {
                return Selection(points:base,supportingTrackPoints:window,unknownReason:nil)
            }
            guard let startIndex = nearest(window,to:first.timestamp), let endIndex = nearest(window,to:last.timestamp), startIndex < endIndex else {
                return unknown("사진 경로의 출발·도착 시각에 맞는 위치 기록을 하나로 고를 수 없습니다. 동시각 충돌이나 기록 공백을 검토하세요.",evidence:window)
            }
            let slice = Array(window[startIndex...endIndex])
            guard let start = slice.first, let end = slice.last,
                  slice.count >= 2,
                  abs(start.timestamp.timeIntervalSince(first.timestamp)) <= 120,
                  abs(last.timestamp.timeIntervalSince(end.timestamp)) <= 120,
                  GeoMath.distance(first.coordinate,start.coordinate) <= 200,
                  GeoMath.distance(last.coordinate,end.coordinate) <= 200 else {
                return unknown("동시간의 위치 기록이 사진의 출발·도착 위치와 이어지지 않습니다. 자료·시각 보정을 검토하세요.",evidence:slice)
            }
            if (start.timestamp == first.timestamp && GeoMath.distance(start.coordinate,first.coordinate) > 1) ||
                (end.timestamp == last.timestamp && GeoMath.distance(end.coordinate,last.coordinate) > 1) {
                return unknown("같은 시각의 사진과 위치 기록이 다른 위치를 가리킵니다. 위치·시각을 보정하세요.",evidence:slice)
            }
            guard slice.allSatisfy({ ($0.accuracyMeters ?? 0) <= 200 }),
                  zip(slice,slice.dropFirst()).allSatisfy({ a,b in
                      let elapsed = b.timestamp.timeIntervalSince(a.timestamp)
                      return elapsed > 0 && elapsed <= 600 && GeoMath.distance(a.coordinate,b.coordinate)/elapsed <= 70
                  }) else {
                return unknown("위치 기록에 넓은 오차·공백·시각 충돌·비현실적인 속도가 있어 경유점을 확정하지 않습니다.",evidence:slice)
            }
            matching.append(slice)
        }
        guard let track = matching.first else { return Selection(points:base,supportingTrackPoints:[],unknownReason:nil) }
        guard matching.count == 1 else {
            return unknown("같은 시간대에 여러 출처·구간의 위치 기록이 있어 하나를 임의로 선택하지 않습니다. 연결한 자료를 검토하세요.")
        }
        // Preserve every supporting sample even when an exact-time duplicate uses a photo anchor.
        var merged: [TrackObservation] = []
        let interior = track.filter { $0.timestamp > first.timestamp && $0.timestamp < last.timestamp }
        for point in (base+interior).sorted(by:Self.ordered) {
            if let previous = merged.last, previous.timestamp == point.timestamp {
                guard GeoMath.distance(previous.coordinate,point.coordinate) <= 1 else {
                    return unknown("같은 시각의 사진과 위치 기록이 다른 위치를 가리킵니다. 위치·시각을 보정하세요.",evidence:track)
                }
                if point.origin.isPhotoEvidence { merged[merged.count-1] = point }
            } else { merged.append(point) }
        }
        guard merged.count <= 2000 else { return unknown("사진과 위치 기록을 합친 경유점이2,000개를 넘어 구간 검토가 필요합니다.",evidence:track) }
        return Selection(points:merged,supportingTrackPoints:track,unknownReason:nil)
    }
    private static func ordered(_ a: TrackObservation,_ b: TrackObservation) -> Bool {
        a.timestamp == b.timestamp ? a.id.uuidString < b.id.uuidString : a.timestamp < b.timestamp
    }
    private func nearest(_ points:[TrackObservation],to time:Date) -> Int? {
        guard let minimum = points.map({ abs($0.timestamp.timeIntervalSince(time)) }).min(), minimum <= 120 else { return nil }
        let candidates = points.indices.filter { abs(points[$0].timestamp.timeIntervalSince(time)) == minimum }
        guard let first = candidates.first,
              candidates.allSatisfy({ GeoMath.distance(points[first].coordinate,points[$0].coordinate) <= 1 }) else { return nil }
        return first
    }
    private func bound(_ points: [TrackObservation],_ time: Date,after: Bool) -> Int {
        var low = 0, high = points.count
        while low < high {
            let mid = low+(high-low)/2
            if points[mid].timestamp < time || (after && points[mid].timestamp == time) { low = mid+1 } else { high = mid }
        }
        return low
    }
}
