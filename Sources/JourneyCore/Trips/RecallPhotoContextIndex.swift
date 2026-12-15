import Foundation

/// Separate priorities avoid choosing a provider interpretation over a human-reviewed context.
/// Prefix maxima prune expired intervals; pathological overlaps fall back rather than scan unboundedly.
struct RecallPhotoContextIndex {
    private struct Intervals {
        let values: [RecallPhotoEpisodeContext]
        let maximumEnds: [Date]
        init(_ contexts: [RecallPhotoEpisodeContext]) {
            values = contexts.sorted { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
            var maximum = Date.distantPast
            maximumEnds = values.map { maximum = max(maximum, $0.end); return maximum }
        }
        enum Match { case none, unique(RecallPhotoEpisodeContext), ambiguous }
        func match(_ photo: TripPhotoMoment, at time: Date) throws -> Match {
            var low = 0, high = values.count
            while low < high { let middle = (low + high) / 2; if values[middle].start <= time { low = middle + 1 } else { high = middle } }
            var offset = low - 1, examined = 0
            var found: RecallPhotoEpisodeContext?
            while offset >= 0, maximumEnds[offset] >= time {
                try Task.checkCancellation()
                guard examined < 512 else { return .ambiguous }
                let value = values[offset]; examined += 1; offset -= 1
                let includesEndpoints = value.basis == .reviewedExcursion || value.basis == .stationVicinity || value.basis == .landmarkVisit
                    || value.basis == .ticketFlight
                // A ticket's flight names its photos whether or not they have a position.
                if value.basis == .ticketFlight {
                    guard let members = value.memberPhotoIDs, members.contains(photo.id), time >= value.start, time <= value.end else { continue }
                    if found != nil { return .ambiguous }
                    found = value
                    continue
                }
                guard includesEndpoints || time < value.end || (value.start == value.end && time == value.start) else { continue }
                if let members = value.memberPhotoIDs {
                    guard (includesEndpoints || time > value.start), time <= value.end, members.contains(photo.id), photo.coordinate != nil,
                          photo.locationBasis == .embedded || (value.basis == .landmarkVisit && photo.locationBasis == .reviewedEstimate) else { continue }
                }
                if value.basis != .stationVicinity, value.basis != .landmarkVisit, !value.basis.isMovement, let photoCoordinate = photo.coordinate, let place = value.coordinate,
                   GeoMath.distance(photoCoordinate, place) > value.radiusMeters { continue }
                if let previous = found {
                    // Adjacent movement records may share the same photo at the same station.
                    if previous.basis == .stationVicinity, value.basis == .stationVicinity,
                       previous.title == value.title, previous.coordinate == value.coordinate,
                       previous.sourcePath == value.sourcePath { continue }
                    return .ambiguous
                }
                found = value
            }
            return found.map(Match.unique) ?? .none
        }
    }
    private let reviewed: Intervals
    private let provider: Intervals
    private let stations: Intervals
    private let waterRoutes: Intervals
    private let landmarks: Intervals
    private let tickets: Intervals
    init(_ contexts: [RecallPhotoEpisodeContext]) throws {
        guard contexts.count <= 10_000, Set(contexts.map(\.id)).count == contexts.count else { throw LibraryError.temporal(String(localized: "사진 묶음의 중복·과도한 단서를 확인하세요.")) }
        for context in contexts { try context.validate() }
        reviewed = Intervals(contexts.filter { $0.basis.isReviewed && !$0.basis.isWaterRoute })
        waterRoutes = Intervals(contexts.filter { $0.basis.isWaterRoute })
        stations = Intervals(contexts.filter { $0.basis == .stationVicinity })
        landmarks = Intervals(contexts.filter { $0.basis == .landmarkVisit })
        tickets = Intervals(contexts.filter { $0.basis == .ticketFlight })
        provider = Intervals(contexts.filter { !$0.basis.isReviewed && $0.basis != .stationVicinity && $0.basis != .landmarkVisit && $0.basis != .ticketFlight })
    }
    func context(for photo: TripPhotoMoment) throws -> RecallPhotoEpisodeContext? {
        guard photo.manualAnchor == nil, let time = photo.time else { return nil }
        switch try reviewed.match(photo, at: time) {
        case .unique(let context): return context
        case .ambiguous: return nil
        case .none:
            switch try tickets.match(photo, at: time) {
            case .unique(let context): return context
            case .ambiguous: return nil
            case .none: break
            }
            switch try provider.match(photo, at: time) {
            case .unique(let context): return context
            case .ambiguous: return nil
            case .none: break
            }
            switch try waterRoutes.match(photo, at: time) {
            case .unique(let context): return context
            case .ambiguous: return nil
            case .none: break
            }
            switch try landmarks.match(photo, at: time) {
            case .unique(let context): return context
            case .ambiguous: return nil
            case .none: break
            }
            if case .unique(let station) = try stations.match(photo, at: time) { return station }
            return nil
        }
    }
}
