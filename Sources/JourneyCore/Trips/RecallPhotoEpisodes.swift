import Foundation

public enum RecallPhotoEpisodes {
    public static let radiusMeters = 250.0
    public static let maximumGapSeconds = 90.0 * 60
    /// Photos with no position on either side: only a steady run belongs together, so a day of shooting
    /// without GPS splits at each pause between stops instead of becoming one group.
    public static let unlocatedGapSeconds = 25.0 * 60
    /// When supplied, the projected journey days are the same boundaries used by Recall's timeline.
    /// `placed` are photos with no recorded position whose `coordinate` is where the app put them from the
    /// photos before and after: such a photo goes with the group of the photos it was placed from (inside
    /// a place's context too, which only recorded positions establish), never cutting it in two.
    public static func groups(_ photos: [TripPhotoMoment], timeZoneID: String, contexts: [RecallPhotoEpisodeContext] = [], days: [TripRecallDay]? = nil,
                              placed: Set<UUID> = []) throws -> [RecallPhotoEpisode] {
        guard photos.count <= 100_000, Set(photos.map(\.id)).count == photos.count,
              let zone = TimeZone(identifier: timeZoneID),
              photos.allSatisfy({ $0.time?.timeIntervalSince1970.isFinite ?? true }) else {
            throw LibraryError.temporal(String(localized: "사진 묶음은 유효한 시간대와 중복 없는 사진 100,000장까지 표시합니다."))
        }
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
        let orderedDays = days?.sorted { $0.interval.start < $1.interval.start }
        let ordered = photos.sorted {
            if $0.time == $1.time { return $0.id.uuidString < $1.id.uuidString }
            if let a = $0.time, let b = $1.time { return a < b }
            return $0.time != nil
        }
        let contextIndex = try RecallPhotoContextIndex(contexts)
        var currentContext: RecallPhotoEpisodeContext?
        var result: [RecallPhotoEpisode] = [], current: [TripPhotoMoment] = []
        var coordinateAnchor: GeoCoordinate?
        var dayIndex = 0
        var transitionIndex = 0
        var activeDayIndex: Int?
        var activeTransitionIndex = 0
        for photo in ordered {
            try Task.checkCancellation()
            if let orderedDays {
                guard let time = photo.time else { continue }
                while dayIndex < orderedDays.count, orderedDays[dayIndex].interval.end <= time {
                    dayIndex += 1
                    transitionIndex = 0
                }
                guard dayIndex < orderedDays.count else { break }
                let day = orderedDays[dayIndex]
                guard day.contains(time) else { continue }
                while transitionIndex < day.transitions.count, day.transitions[transitionIndex].time <= time {
                    transitionIndex += 1
                }
                if activeDayIndex != dayIndex || activeTransitionIndex != transitionIndex {
                    if !current.isEmpty { result.append(episode(current, context: currentContext, placed: placed)) }
                    current = []; coordinateAnchor = nil
                    activeDayIndex = dayIndex; activeTransitionIndex = transitionIndex
                    let zoneID = day.timeZoneID(at: time, fallback: timeZoneID)
                    guard let localZone = TimeZone(identifier: zoneID) else {
                        throw LibraryError.temporal(String(localized: "사진 묶음의 현지 시간대를 확인하세요."))
                    }
                    calendar.timeZone = localZone
                }
            }
            if let coordinate = photo.coordinate { _ = try GeoCoordinate(latitude: coordinate.latitude, longitude: coordinate.longitude) }
            // A placed photo's context is read as it was recorded, without the position it was given.
            let context = try contextIndex.context(for: placed.contains(photo.id) ? TripPhotoMoment(photoID: photo.photoID, time: photo.time, coordinate: nil,
                locationBasis: photo.locationBasis, clockRevisionID: photo.clockRevisionID, locationRevisionID: photo.locationRevisionID,
                manualAnchor: photo.manualAnchor) : photo)
            let isPlaced = placed.contains(photo.id) && photo.manualAnchor == nil && context == nil
            if let first = current.first, let last = current.last {
                // A move's context has no place to stand in: a placed photo it did not take by its time is not on it.
                if isPlaced, let currentContext, currentContext.basis != .ticketFlight, !currentContext.basis.isMovement,
                   follows(photo, last: last, coordinateAnchor: coordinateAnchor, calendar: calendar, context: currentContext) {
                    // Placed from the photos of this place: it stays with them.
                } else if let context, currentContext == nil, context.basis != .ticketFlight,
                          current.allSatisfy({ placed.contains($0.id) && $0.manualAnchor == nil }),
                          leadsInto(current, photo: photo, last: last, coordinateAnchor: coordinateAnchor, calendar: calendar, context: context) {
                    // Photos placed from this place's first recorded one, ahead of it: the place's group starts with them.
                    currentContext = context
                } else if !canJoin(photo, first: first, last: last, coordinateAnchor: coordinateAnchor, calendar: calendar, context: context, currentContext: currentContext) {
                    result.append(episode(current, context: currentContext, placed: placed)); current = []; coordinateAnchor = nil
                }
            }
            if current.isEmpty { currentContext = context }
            current.append(photo)
            if coordinateAnchor == nil { coordinateAnchor = photo.coordinate }
        }
        if !current.isEmpty { result.append(episode(current, context: currentContext, placed: placed)) }
        return result
    }
    private static func canJoin(_ photo: TripPhotoMoment, first: TripPhotoMoment, last: TripPhotoMoment, coordinateAnchor: GeoCoordinate?, calendar: Calendar, context: RecallPhotoEpisodeContext?, currentContext: RecallPhotoEpisodeContext?) -> Bool {
        guard let time = photo.time, let previous = last.time, calendar.isDate(time, inSameDayAs: previous) else { return false }
        // A flight's photos aboard are one move however long between them.
        if let context, context.basis == .ticketFlight, context.id == currentContext?.id { return true }
        guard time.timeIntervalSince(previous) < maximumGapSeconds else { return false }
        if context != nil || currentContext != nil { return context?.id == currentContext?.id }
        let firstName = name(first), nextName = name(photo)
        if firstName != nil || nextName != nil {
            guard firstName == nextName else { return false }
            let aPlace = first.manualAnchor?.mapPlace, bPlace = photo.manualAnchor?.mapPlace
            if aPlace != nil || bPlace != nil { return aPlace?.id == bPlace?.id }
            if let a = coordinateAnchor, let b = photo.coordinate { return GeoMath.distance(a,b) <= radiusMeters }
            return true
        }
        switch (first.coordinate, photo.coordinate) {
        case let (a?, b?): return GeoMath.distance(a,b) <= radiusMeters
        case (nil,nil): return time.timeIntervalSince(previous) < unlocatedGapSeconds
        default: return false
        }
    }
    /// Whether a photo placed from its neighbours (or the place's first recorded photo after placed ones)
    /// stands where the group's place is: near its first position or within the context's own place.
    private static func follows(_ photo: TripPhotoMoment, last: TripPhotoMoment, coordinateAnchor: GeoCoordinate?, calendar: Calendar,
                                context: RecallPhotoEpisodeContext) -> Bool {
        guard let time = photo.time, let previous = last.time, calendar.isDate(time, inSameDayAs: previous),
              time.timeIntervalSince(previous) < maximumGapSeconds, let coordinate = photo.coordinate else { return false }
        if let anchor = coordinateAnchor, GeoMath.distance(anchor, coordinate) <= radiusMeters { return true }
        if let place = context.coordinate, GeoMath.distance(place, coordinate) <= max(context.radiusMeters, radiusMeters) { return true }
        return false
    }
    /// Whether placed photos ahead of a place's first recorded photo (`photo`) were taken at that place: the
    /// recorded photo stands near the first of them, or every one of them stands within the place. Placed
    /// photos on the way there stay a group of their own.
    private static func leadsInto(_ current: [TripPhotoMoment], photo: TripPhotoMoment, last: TripPhotoMoment, coordinateAnchor: GeoCoordinate?,
                                  calendar: Calendar, context: RecallPhotoEpisodeContext) -> Bool {
        guard let time = photo.time, let previous = last.time, calendar.isDate(time, inSameDayAs: previous),
              time.timeIntervalSince(previous) < maximumGapSeconds, let coordinate = photo.coordinate else { return false }
        if let anchor = coordinateAnchor, GeoMath.distance(anchor, coordinate) <= radiusMeters { return true }
        guard let place = context.coordinate else { return false }
        let reach = max(context.radiusMeters, radiusMeters)
        return current.allSatisfy { $0.coordinate.map { GeoMath.distance(place, $0) <= reach } ?? false }
    }
    /// The place name the owner gave, if any: a pin without a name is grouped by its position.
    private static func name(_ photo: TripPhotoMoment) -> String? {
        guard let name = photo.manualAnchor?.placeName, !name.isEmpty else { return nil }
        return name.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive,.diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    /// A group whose only positions are placed ones is unlocated: a placed position joins a group, never
    /// founds or names one.
    private static func episode(_ photos: [TripPhotoMoment], context: RecallPhotoEpisodeContext?, placed: Set<UUID>) -> RecallPhotoEpisode {
        let recorded = photos.contains { $0.coordinate != nil && !(placed.contains($0.id) && $0.manualAnchor == nil) }
        return RecallPhotoEpisode(photos: photos, kind: context != nil ? .context : (name(photos[0]) != nil ? .humanPlace : (recorded ? .nearbyPhotos : .unlocated)), context: context)
    }
}
