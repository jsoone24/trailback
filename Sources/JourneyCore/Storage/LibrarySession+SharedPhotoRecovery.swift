import Foundation

/// What the app estimated for one received photo of a trip: why it looks received, and the time and
/// place it was placed at, by which rule and from which photos. It is kept apart from the owner's
/// own corrections and is never written to the original file. When the estimate sets the photo's
/// time, it does so through a clock revision marked as an estimate (`ClockParameters.estimatedCaptureTime`),
/// so the itinerary, the days and the analysis order the photo by it while every label, reference
/// and export treats it as inferred, never as the owner's time. The history keeps what was there
/// before. A later owner correction wins; the next run then leaves the photo alone.
public struct SharedPhotoEstimateRevision: Codable, Identifiable, Equatable, Sendable {
    public enum OwnerDecision: String, Codable, Sendable { case confirmed, rejected }
    public let id: UUID
    public let tripID: UUID
    public let photoID: UUID
    public let detection: SharedPhotoDetection
    /// Nil when nothing placed the photo (it stays on its day as "시각 미확인"), or when withdrawn.
    public let estimate: SharedPhotoRecovery.Estimate?
    /// The clock revision this estimate wrote, when it set the photo's time; for an owner decision,
    /// the clock revision the decision wrote.
    public let clockRevisionID: UUID?
    /// For a confirmation: the location revision that pinned the estimated place.
    public var locationRevisionID: UUID?
    public let ownerDecision: OwnerDecision?
    public let method: String
    public let featureAlgorithm: String
    public let createdAt: Date
    public let supersedesID: UUID?

    public var isActive: Bool { estimate != nil && ownerDecision != .rejected }

    /// Why the photo was placed where it is, as the owner reads it.
    public var explanation: String {
        let received = detection.summary
        guard let estimate, ownerDecision != .rejected else {
            if ownerDecision == .rejected { return String(localized: "받은 사진의 추정을 거두었습니다. \(String(describing: received)).") }
            return String(localized: "\(String(describing: received)). 비슷한 장면을 찾지 못해 시각과 위치를 정하지 않았습니다.")
        }
        let witnesses = estimate.witnessPhotoIDs.count
        let reason: String
        switch estimate.rule {
        case .sameImage: reason = String(localized: "내 사진과 거의 같은 사진이라 그 사진의 촬영 시각과 위치를 따랐습니다.")
        case .sameScene: reason = String(localized: "같은 장면을 찍은 내 사진 \(String(describing: witnesses))장과 비슷해 그 무렵에 놓았습니다.")
        case .batchOrder: reason = String(localized: "함께 받은 사진들의 순서로 앞뒤 사진의 추정 시각 사이에 놓았습니다.")
        case .localModel: reason = String(localized: "이 Mac의 사진 모델이 여행지 후보 가운데 이곳을 골랐습니다.")
        case .gpsTime: reason = String(localized: "사진에 남은 GPS 시각과 위치가 앞뒤 사진과 맞아 그 시각에 놓았습니다.")
        case .ownPlace: reason = String(localized: "사진에 남은 위치에서 찍은 내 사진 \(String(describing: witnesses))장의 시간대에 놓았습니다.")
        case .sameStay: reason = String(localized: "비슷한 내 사진 \(String(describing: witnesses))장이 모두 한 곳에 머문 동안이라 그 사이에 놓았습니다.")
        }
        return String(localized: "\(String(describing: received)). \(String(describing: reason)) 추정이며 원본 사진은 그대로입니다.")
    }
}

/// What a recovery run needs, read in one go so the slow work runs outside the library.
public struct SharedPhotoRecoveryPlan: Sendable {
    public let tripID: UUID
    public let tripRevisionID: UUID
    public let trip: DateInterval
    public let timeZoneID: String
    public let targets: [SharedPhotoRecovery.Target]
    public let references: [SharedPhotoRecovery.Reference]
    /// Received photos the owner already decided about, or whose time and place need nothing.
    public let settledPhotoIDs: Set<UUID>
    /// Whether an earlier run placed a photo the owner has not decided about (it may need withdrawing).
    public let hasActiveEstimates: Bool
}

public struct SharedPhotoRecoveryOutcome: Equatable, Sendable {
    /// Photos of the trip that look received from someone else and still need a time or a place.
    public let received: Int
    /// Of those, the ones now placed by an estimate.
    public let estimated: Int
    /// Clock revisions written or withdrawn: the trip's analysis must be brought up to date.
    public let timesChanged: Int
    /// Received photos the trip did not hold that a clear match brought into it.
    public let joined: Int
    /// Photos whose visual feature is still to be computed. Nothing is estimated until every photo a
    /// received photo could match has one, so a later run never undoes what an incomplete one decided.
    public let pendingFeatures: Int
    public init(received: Int, estimated: Int, timesChanged: Int, joined: Int = 0, pendingFeatures: Int = 0) {
        self.received = received; self.estimated = estimated; self.timesChanged = timesChanged; self.joined = joined
        self.pendingFeatures = pendingFeatures
    }
}

extension LibrarySession {
    static let sharedPhotoEstimateKind = "sharedPhotoEstimate"
    /// The start of every clock revision reason this feature writes; anything else is the owner's (or another rule's).
    public static let sharedPhotoTimeReason = "받은 사진의 촬영 시각을 추정했습니다."

    /// Every estimate record of a trip, oldest first.
    public func sharedPhotoEstimateHistory(tripID: UUID) throws -> [SharedPhotoEstimateRevision] {
        try database.entities(Self.sharedPhotoEstimateKind, as: SharedPhotoEstimateRevision.self).filter { $0.tripID == tripID }
    }

    /// The latest record of each received photo of a trip, placed or not.
    public func sharedPhotoEstimates(tripID: UUID) throws -> [UUID: SharedPhotoEstimateRevision] {
        var latest: [UUID: SharedPhotoEstimateRevision] = [:]
        for revision in try sharedPhotoEstimateHistory(tripID: tripID) { latest[revision.photoID] = revision }
        return latest
    }

    /// Where received photos without a position of their own are estimated to have been taken, for the
    /// map's inferred pins: each estimate that has a place. A photo the owner placed, kept at its
    /// recorded position or hid, or whose estimate they rejected, is not included.
    public func sharedPhotoPlacements(tripID: UUID) throws -> [UUID: SharedPhotoRecovery.Estimate] {
        // Only the photos' location revisions are asked for, so the track points are not read for it.
        let temporal = TemporalSnapshot(sources: [], points: [], clockRevisions: [],
            locationRevisions: try database.entities("locationRevision", as: PhotoLocationRevision.self), intervals: [])
        let choices = try photoPlacementChoices(tripID: tripID)
        var result: [UUID: SharedPhotoRecovery.Estimate] = [:]
        for (id, revision) in try sharedPhotoEstimates(tripID: tripID) where revision.isActive {
            guard let estimate = revision.estimate, estimate.coordinate != nil, revision.detection.needsPlace,
                  !Self.placesPhoto(temporal.locationRevision(for: id)), choices[id] != .recorded, choices[id] != .hidden else { continue }
            result[id] = estimate
        }
        return result
    }

    /// How long after the trip a received photo may have arrived and still be looked for in it.
    static let sharedPhotoJoinDays = 45.0

    /// A clock revision this feature wrote: an estimate, or the withdrawal of one.
    nonisolated func isSharedPhotoEstimate(_ revision: ClockRevision?) -> Bool {
        revision?.parameters?.isEstimate == true || revision?.reason.hasPrefix(Self.sharedPhotoTimeReason) == true
    }

    /// Whether a location revision gives the photo a place (an estimate or the owner's pin or name). A
    /// revision that only cleared an earlier one leaves the photo unplaced.
    static func placesPhoto(_ location: PhotoLocationRevision?) -> Bool { location?.estimate != nil || location?.manualAnchor != nil }

    /// Reads the trip's photos: which look received and need a time or a place (targets), and which
    /// of the traveller's photos have a trusted time to borrow from (references). A received photo the
    /// trip does not hold is a target too when a messenger named it during the trip or in the weeks
    /// after, no other trip holds it and it was never taken out of this one.
    public func prepareSharedPhotoRecovery(tripID: UUID) throws -> SharedPhotoRecoveryPlan {
        let trips = try tripSnapshot()
        guard let revision = trips.trips.first(where: { $0.trip.id == tripID }) else { throw LibraryError.temporal(String(localized: "보관함에서 여행을 찾을 수 없습니다.")) }
        let trip = revision.trip
        let members = Set(trip.photoIDs)
        let everHeld = Set(trips.revisions.filter { $0.trip.id == tripID }.flatMap(\.trip.photoIDs))
        let elsewhere = Set(trips.trips.filter { $0.trip.id != tripID }.flatMap(\.trip.photoIDs))
        let joinUntil = trip.end.addingTimeInterval(Self.sharedPhotoJoinDays * 86_400)
        let temporal = try temporalSnapshot()
        let choices = try photoPlacementChoices(tripID: tripID)
        let earlier = try sharedPhotoEstimates(tripID: tripID).values
        let decided = Set(earlier.filter { $0.ownerDecision != nil }.map(\.photoID))
        let zones = [TimeZone(identifier: trip.timeZoneID), TimeZone.current].compactMap { $0 }
        let interval = DateInterval(start: trip.start, end: trip.end)
        let photos = try database.photos()
        // Times a tool stamped when the photos were saved: never a photo's own time, whatever its name or camera.
        let placeholders = try placeholderTimePhotoIDs(in: trip, photos: photos)
        // Each photo is read on its own: in runs of photos, all runs at once, joined in order; both lists are sorted after.
        let run = max(256, photos.count / (RoutingTuning.workers * 4) + 1)
        let parts = try ParallelWork.orderedMap(Array(stride(from: 0, to: photos.count, by: run))) { first in
            var targets: [SharedPhotoRecovery.Target] = [], references: [SharedPhotoRecovery.Reference] = [], settled = Set<UUID>()
            let gpsClock = DateFormatter()
            gpsClock.locale = Locale(identifier: "en_US_POSIX"); gpsClock.timeZone = .gmt; gpsClock.dateFormat = "yyyy:MM:dd HH:mm:ss"
            for photo in photos[first..<min(first + run, photos.count)] {
                let clock = temporal.clockRevision(for: photo.id)
                let ours = isSharedPhotoEstimate(clock)
                // The owner's own time: any clock revision that is not this estimate, the assumed-zone rule or the placeholder rule.
                let ownerTime = clock != nil && !ours && clock?.reason.hasPrefix(Self.assumedZoneReason) != true
                    && clock?.reason.hasPrefix(Self.placeholderTimeReason) != true
                guard members.contains(photo.id) else {
                    guard SharedPhotoDetector.mayBeMessengerName(photo.filename), !ownerTime, !everHeld.contains(photo.id),
                          !elsewhere.contains(photo.id), !decided.contains(photo.id),
                          let detection = SharedPhotoDetector.detect(filename: photo.filename, metadata: photo.metadata,
                              fileModified: photo.fingerprint.modified, zones: zones),
                          detection.needsTime, detection.channel != nil, detection.channel != .screenshot,
                          let latest = detection.latestCapture, latest >= trip.start, latest <= joinUntil else { continue }
                    targets.append(.init(id: photo.id, detection: detection, joinsTrip: true))
                    continue
                }
                var detection = SharedPhotoDetector.detect(filename: photo.filename, metadata: photo.metadata,
                    fileModified: photo.fingerprint.modified, zones: zones)
                let placeholder = placeholders.contains(photo.id) && !ownerTime
                var fix: SharedPhotoRecovery.Fix?
                if placeholder {
                    let hasCamera = !(photo.metadata.camera ?? "").trimmingCharacters(in: .whitespaces).isEmpty
                    let coordinate = referenceCoordinate(photo, location: nil)
                    detection = SharedPhotoDetection(
                        reasons: [.placeholderTime] + (hasCamera ? [] : [.noCamera]) + (coordinate == nil ? [.noGPS] : []),
                        channel: detection?.channel, latestCapture: detection?.latestCapture ?? photo.fingerprint.modified,
                        boundBasis: detection?.boundBasis ?? .fileDate, sequence: nil, needsTime: true, needsPlace: coordinate == nil)
                    fix = coordinate.map { .init(coordinate: $0, gpsTime: photo.metadata.gpsTimestamp.flatMap(gpsClock.date(from:))) }
                }
                // An estimate is not the photo's own time; a withdrawn one (no parameters) leaves the file's time.
                let estimatedTime = clock?.parameters?.isEstimate == true
                let ownTime: Date? = estimatedTime ? nil
                    : (try? CameraClock.resolve(photo.metadata, parameters: ours ? nil : clock?.parameters))?.corrected
                if let detection {
                    let location = temporal.locationRevision(for: photo.id)
                    let placeDecided = Self.placesPhoto(location) || [.recorded, .hidden, .confirmed].contains(choices[photo.id])
                    let needsTime = detection.needsTime && !ownerTime
                    let needsPlace = detection.needsPlace && !placeDecided
                    if decided.contains(photo.id) || (!needsTime && !needsPlace) {
                        settled.insert(photo.id)
                    } else if needsTime {
                        targets.append(.init(id: photo.id, detection: detection, fix: fix))
                        continue
                    } else if let ownTime, interval.contains(ownTime) {
                        targets.append(.init(id: photo.id, detection: detection, knownTime: ownTime))
                    } else { settled.insert(photo.id) }
                }
                // A photo with a trusted time of its own lends it to received copies of the same scene.
                guard detection?.needsTime != true || ownerTime, let time = ownTime, interval.contains(time) else { continue }
                references.append(.init(id: photo.id, time: time, coordinate: referenceCoordinate(photo, location: temporal.locationRevision(for: photo.id))))
            }
            return (targets: targets, references: references, settled: settled)
        }
        let targets = parts.flatMap(\.targets), references = parts.flatMap(\.references)
        let settled = parts.reduce(into: Set<UUID>()) { $0.formUnion($1.settled) }
        return SharedPhotoRecoveryPlan(tripID: tripID, tripRevisionID: revision.id, trip: interval, timeZoneID: trip.timeZoneID,
            targets: targets.sorted { $0.id.uuidString < $1.id.uuidString }, references: references.sorted { $0.time < $1.time },
            settledPhotoIDs: settled, hasActiveEstimates: earlier.contains { $0.ownerDecision == nil && $0.estimate != nil })
    }

    private nonisolated func referenceCoordinate(_ photo: PhotoRecord, location: PhotoLocationRevision?) -> GeoCoordinate? {
        if let pin = location?.manualAnchor?.coordinate { return pin }
        if let estimate = location?.estimate?.coordinate { return estimate }
        guard let latitude = photo.metadata.latitude, let longitude = photo.metadata.longitude,
              (photo.metadata.horizontalPositioningErrorMeters ?? 0) <= PhotoFixFusion.coarseAccuracyMeters,
              let coordinate = try? GeoCoordinate(latitude: latitude, longitude: longitude), !coordinate.isNullIsland else { return nil }
        return coordinate
    }

    /// Keeps the run's estimates. A new or changed estimate gets a new record and, when it sets the time,
    /// a clock revision; one no longer made is withdrawn and the time it replaced comes back. Photos the
    /// owner decided about are never touched. Refused when the trip changed since the plan was read.
    public func recordSharedPhotoEstimates(_ plan: SharedPhotoRecoveryPlan, estimates: [UUID: SharedPhotoRecovery.Estimate]) throws -> SharedPhotoRecoveryOutcome {
        // This pass can reset the clocks of many received photos at once: the database as it was is kept first.
        snapshotBeforeAutomaticRewrite("received photo times")
        try database.execute("BEGIN IMMEDIATE")
        do {
            guard let tripRevision = try currentTrip(id: plan.tripID),
                  tripRevision.id == plan.tripRevisionID else { throw AIPhotoError.staleInput }
            var joining: [UUID] = []
            let latest = try sharedPhotoEstimates(tripID: plan.tripID)
            let history = try database.entities("clockRevision", as: ClockRevision.self)
            var clocks: [UUID: ClockRevision] = [:], byID: [UUID: ClockRevision] = [:]
            for revision in history { clocks[revision.photoID] = revision; byID[revision.id] = revision }
            // With a clock record or the trip unreadable an estimate could replace a time the owner set: it waits.
            guard !database.leftOutRows(of: "clockRevision", "tripRevision") else { throw AIPhotoError.staleInput }
            let now = Date()
            var timesChanged = 0, estimated = 0
            func restoreClock(_ photoID: UUID) throws {
                // Only a time still set by an estimate; a withdrawal already put the earlier one back.
                guard let current = clocks[photoID], current.parameters?.isEstimate == true else { return }
                // Back to the newest revision this feature did not write.
                var previous = current.supersedesID.flatMap { byID[$0] }
                while let candidate = previous, isSharedPhotoEstimate(candidate) { previous = candidate.supersedesID.flatMap { byID[$0] } }
                let restored = ClockRevision(id: UUID(), photoID: photoID, parameters: previous?.parameters, createdAt: now,
                    reason: previous?.reason ?? (Self.sharedPhotoTimeReason + " 추정을 거두어 사진 자체의 시각으로 되돌렸습니다."), supersedesID: current.id)
                try database.insert(restored, id: restored.id, kind: "clockRevision")
                clocks[photoID] = restored; byID[restored.id] = restored
                timesChanged += 1
            }
            for target in plan.targets {
                try Task.checkCancellation()
                let previous = latest[target.id]
                guard previous?.ownerDecision == nil else { continue }
                // Only a moment inside the trip is kept.
                let estimate = estimates[target.id].flatMap { plan.trip.contains($0.time) ? $0 : nil }
                // A photo the trip does not hold comes in only on a clear match; otherwise nothing is kept.
                if target.joinsTrip {
                    guard let estimate, SharedPhotoRecovery.joins(estimate) else { continue }
                    joining.append(target.id)
                }
                var clockID: UUID?
                if target.knownTime == nil {
                    let current = clocks[target.id]
                    if let estimate {
                        if current?.parameters?.estimatedCaptureTime == estimate.time { clockID = current?.id }
                        else {
                            let zone = estimate.coordinate.flatMap { LocationTimeZone.identifier(near: $0) } ?? plan.timeZoneID
                            let revision = ClockRevision(id: UUID(), photoID: target.id,
                                parameters: ClockParameters(timeZoneID: zone, estimatedCaptureTime: estimate.time), createdAt: now,
                                reason: Self.sharedPhotoTimeReason + " " + Self.ruleText(estimate.rule), supersedesID: current?.id)
                            try database.insert(revision, id: revision.id, kind: "clockRevision")
                            clocks[target.id] = revision; byID[revision.id] = revision
                            clockID = revision.id; timesChanged += 1
                        }
                    } else { try restoreClock(target.id) }
                }
                if estimate != nil { estimated += 1 }
                let record = SharedPhotoEstimateRevision(id: UUID(), tripID: plan.tripID, photoID: target.id, detection: target.detection,
                    estimate: estimate, clockRevisionID: clockID, ownerDecision: nil, method: SharedPhotoRecovery.method,
                    featureAlgorithm: SharedPhotoFeatureStore.algorithm, createdAt: now, supersedesID: previous?.id)
                if let previous, previous.detection == record.detection, previous.estimate == record.estimate,
                   previous.clockRevisionID == record.clockRevisionID { continue }
                try database.insert(record, id: record.id, kind: Self.sharedPhotoEstimateKind)
            }
            // A photo that is no longer a target (the owner set its time or place, or it left the trip)
            // keeps the owner's value: the estimate is withdrawn, and a time it set comes back off.
            let targeted = Set(plan.targets.map(\.id))
            for (photoID, previous) in latest where previous.ownerDecision == nil && previous.estimate != nil && !targeted.contains(photoID) {
                try restoreClock(photoID)
                let withdrawn = SharedPhotoEstimateRevision(id: UUID(), tripID: plan.tripID, photoID: photoID, detection: previous.detection,
                    estimate: nil, clockRevisionID: nil, ownerDecision: nil, method: SharedPhotoRecovery.method,
                    featureAlgorithm: SharedPhotoFeatureStore.algorithm, createdAt: now, supersedesID: previous.id)
                try database.insert(withdrawn, id: withdrawn.id, kind: Self.sharedPhotoEstimateKind)
            }
            if !joining.isEmpty {
                let trip = tripRevision.trip
                try saveTrip(id: trip.id, title: trip.title, start: trip.start, end: trip.end, timeZoneID: trip.timeZoneID,
                    photoIDs: trip.photoIDs + joining, evidenceSourceIDs: trip.evidenceSourceIDs)
            }
            try database.execute("COMMIT")
            return SharedPhotoRecoveryOutcome(received: plan.targets.filter { !$0.joinsTrip }.count, estimated: estimated,
                timesChanged: timesChanged, joined: joining.count)
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    static func ruleText(_ rule: SharedPhotoRecovery.Estimate.Rule) -> String {
        switch rule {
        case .sameImage: "내 사진과 같은 사진의 촬영 시각입니다."
        case .sameScene: "같은 장면을 찍은 내 사진들의 시각입니다."
        case .batchOrder: "함께 받은 사진들 사이의 시각입니다."
        case .localModel: "이 Mac의 사진 모델이 고른 장소의 시각입니다."
        case .gpsTime: "사진에 남은 GPS 시각입니다."
        case .ownPlace: "사진에 남은 위치에서 찍은 내 사진들의 시각입니다."
        case .sameStay: "비슷한 내 사진들이 찍힌 머문 동안의 시각입니다."
        }
    }

    /// The owner keeps the estimate: its time becomes the owner's own time, and the place shown on the
    /// pin becomes a place the owner confirmed (a pin with the estimate's radius), so the route goes
    /// through what the owner saw. Undone by `reopenSharedPhotoEstimate`, or by correcting either again.
    public func confirmSharedPhotoEstimate(tripID: UUID, photoID: UUID) throws {
        guard let current = try sharedPhotoEstimates(tripID: tripID)[photoID], let estimate = current.estimate,
              current.ownerDecision == nil else { throw LibraryError.temporal(String(localized: "확인할 받은 사진 추정이 없습니다.")) }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let state = try temporalSnapshot()
            var clockID: UUID?, locationID: UUID?
            if let latest = state.clockRevision(for: photoID), let estimated = latest.parameters?.estimatedCaptureTime {
                let owner = ClockRevision(id: UUID(), photoID: photoID,
                    parameters: ClockParameters(timeZoneID: latest.parameters?.timeZoneID, reportedCaptureTime: estimated), createdAt: Date(),
                    reason: "받은 사진의 추정 시각을 직접 확인했습니다. " + Self.ruleText(estimate.rule), supersedesID: latest.id)
                try database.insert(owner, id: owner.id, kind: "clockRevision")
                clockID = owner.id
            }
            let location = state.locationRevision(for: photoID)
            if current.detection.needsPlace, let coordinate = estimate.coordinate, !Self.placesPhoto(location) {
                let digest = try database.photo(id: photoID)?.contentDigest
                let anchor = try ManualPhotoAnchor(placeName: String(localized: "확인한 받은 사진 위치"), coordinate: coordinate,
                    radiusMeters: estimate.radiusMeters.map { min(100_000, max(1, $0)) },
                    reason: "받은 사진의 추정 위치를 직접 확인했습니다. " + Self.ruleText(estimate.rule) + " GPS 측정이 아닙니다.",
                    originalSHA256: digest.flatMap { $0.count == 64 ? $0 : nil })
                let pinned = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: nil, correctedTime: nil,
                    clockRevisionID: clockID ?? state.clockRevision(for: photoID)?.id, createdAt: Date(), reason: anchor.reason,
                    supersedesID: location?.id, manualAnchor: anchor)
                try database.insert(pinned, id: pinned.id, kind: "locationRevision")
                locationID = pinned.id
            }
            try insertOwnerDecision(current, .confirmed, clockRevisionID: clockID, locationRevisionID: locationID)
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// The owner rejects the estimate: the photo goes back to the time it had before and is not
    /// estimated again. Kept as a record, so the history shows both.
    public func rejectSharedPhotoEstimate(tripID: UUID, photoID: UUID) throws {
        guard let current = try sharedPhotoEstimates(tripID: tripID)[photoID], current.ownerDecision == nil else {
            throw LibraryError.temporal(String(localized: "거둘 받은 사진 추정이 없습니다."))
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let history = try database.entities("clockRevision", as: ClockRevision.self).filter { $0.photoID == photoID }
            var clockID: UUID?
            if let latest = history.last, isSharedPhotoEstimate(latest), latest.parameters?.isEstimate == true {
                let byID = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
                var previous = latest.supersedesID.flatMap { byID[$0] }
                while let candidate = previous, isSharedPhotoEstimate(candidate) { previous = candidate.supersedesID.flatMap { byID[$0] } }
                let restored = ClockRevision(id: UUID(), photoID: photoID, parameters: previous?.parameters, createdAt: Date(),
                    reason: previous?.reason ?? "받은 사진의 추정 시각을 거두었습니다.", supersedesID: latest.id)
                try database.insert(restored, id: restored.id, kind: "clockRevision")
                clockID = restored.id
            }
            try insertOwnerDecision(current, .rejected, clockRevisionID: clockID, locationRevisionID: nil)
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// Takes back the owner's confirmation or rejection (Edit ▸ Undo): the time and place the decision
    /// wrote are put back to what they were, and the estimate is the app's again. A time or place the
    /// owner changed since is kept.
    public func reopenSharedPhotoEstimate(tripID: UUID, photoID: UUID) throws {
        let history = try sharedPhotoEstimateHistory(tripID: tripID)
        guard let current = history.last(where: { $0.photoID == photoID }), current.ownerDecision != nil,
              let before = history.first(where: { $0.id == current.supersedesID }) else {
            throw LibraryError.temporal(String(localized: "되돌릴 받은 사진 결정이 없습니다."))
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let clocks = try database.entities("clockRevision", as: ClockRevision.self).filter { $0.photoID == photoID }
            var clockID = before.clockRevisionID
            if let written = current.clockRevisionID, let latest = clocks.last, latest.id == written {
                let prior = latest.supersedesID.flatMap { id in clocks.first { $0.id == id } }
                let restored = ClockRevision(id: UUID(), photoID: photoID, parameters: prior?.parameters, createdAt: Date(),
                    reason: prior?.reason ?? (Self.sharedPhotoTimeReason + " 결정을 되돌렸습니다."), supersedesID: latest.id)
                try database.insert(restored, id: restored.id, kind: "clockRevision")
                clockID = restored.parameters?.isEstimate == true ? restored.id : nil
            }
            if let written = current.locationRevisionID {
                let locations = try database.entities("locationRevision", as: PhotoLocationRevision.self).filter { $0.photoID == photoID }
                if let latest = locations.last, latest.id == written {
                    let prior = latest.supersedesID.flatMap { id in locations.first { $0.id == id } }
                    let restored = PhotoLocationRevision(id: UUID(), photoID: photoID, estimate: prior?.estimate, correctedTime: prior?.correctedTime,
                        clockRevisionID: prior?.clockRevisionID, createdAt: Date(), reason: "받은 사진의 추정 위치 확인을 되돌렸습니다.",
                        supersedesID: latest.id, manualAnchor: prior?.manualAnchor, placeAssociationOnly: prior?.placeAssociationOnly)
                    try database.insert(restored, id: restored.id, kind: "locationRevision")
                }
            }
            let reopened = SharedPhotoEstimateRevision(id: UUID(), tripID: tripID, photoID: photoID, detection: before.detection,
                estimate: before.estimate, clockRevisionID: clockID, ownerDecision: nil, method: before.method,
                featureAlgorithm: before.featureAlgorithm, createdAt: Date(), supersedesID: current.id)
            try database.insert(reopened, id: reopened.id, kind: Self.sharedPhotoEstimateKind)
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func insertOwnerDecision(_ current: SharedPhotoEstimateRevision, _ decision: SharedPhotoEstimateRevision.OwnerDecision,
        clockRevisionID: UUID?, locationRevisionID: UUID?) throws {
        var record = SharedPhotoEstimateRevision(id: UUID(), tripID: current.tripID, photoID: current.photoID, detection: current.detection,
            estimate: current.estimate, clockRevisionID: clockRevisionID, ownerDecision: decision, method: current.method,
            featureAlgorithm: current.featureAlgorithm, createdAt: Date(), supersedesID: current.id)
        record.locationRevisionID = locationRevisionID
        try database.insert(record, id: record.id, kind: Self.sharedPhotoEstimateKind)
    }


    /// The order in which the traveller's photos get their visual feature: those taken shortly before
    /// a received photo was sent first (most photos are passed on the same or the next day), then the
    /// rest of the window, earliest first. Photos after every received photo's window are not needed.
    nonisolated static func featureOrder(references: [SharedPhotoRecovery.Reference], targets: [SharedPhotoRecovery.Target],
        trip: DateInterval) -> [UUID] {
        // Every moment a received photo could be from, as the end of its window.
        var ends: [Date] = []
        for target in targets {
            if let known = target.knownTime { ends.append(min(trip.end, known.addingTimeInterval(7_200))); continue }
            if let hint = target.dayHint { ends.append(min(trip.end, hint.end.addingTimeInterval(3 * 3600))); continue }
            ends.append(target.detection.latestCapture.map { min(trip.end, max(trip.start, $0)) } ?? trip.end)
        }
        ends.sort()
        guard let last = ends.last else { return [] }
        func lead(_ time: Date) -> TimeInterval {
            var low = 0, high = ends.count
            while low < high { let mid = (low + high) / 2; if ends[mid] < time { low = mid + 1 } else { high = mid } }
            return low < ends.count ? ends[low].timeIntervalSince(time) : .infinity
        }
        let needed: [(reference: SharedPhotoRecovery.Reference, lead: TimeInterval)] = references
            .filter { $0.time <= last }.map { ($0, lead($0.time)) }
        let ordered = needed.sorted { a, b in a.lead == b.lead ? a.reference.time < b.reference.time : a.lead < b.lead }
        return ordered.map { $0.reference.id }
    }

    /// The whole run for one trip: read the photos, compute (or reuse) visual features of the received
    /// photos and of the traveller's own, match, then, for photos no match placed, read ticket dates and
    /// ask the local model, and keep the estimates. Runs outside the library actor except for the reads
    /// and the final write. At most `featureLimit` new features per run; until every photo a received
    /// photo could match has its feature, the run estimates nothing (the thresholds and the photos
    /// that rule a match out are only right on the whole set) and a later run carries on.
    /// `questioner` is nil when photo reading by the local model is off. Its answers and the text read
    /// from each photo are kept, so a photo is asked about once for the same candidates and model.
    /// `progress` reports the features computed, then the questions asked, each as done and total.
    public nonisolated func recoverSharedPhotos(tripID: UUID, featureLimit: Int = 4_000, modelQuestions: Int = 24,
        questioner: SharedPhotoQuestioner? = nil,
        progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> SharedPhotoRecoveryOutcome {
        let plan = try await prepareSharedPhotoRecovery(tripID: tripID)
        guard !plan.targets.isEmpty else {
            // Most trips have no received photo: nothing to write unless an earlier estimate must be withdrawn.
            guard plan.hasActiveEstimates else { return SharedPhotoRecoveryOutcome(received: 0, estimated: 0, timesChanged: 0) }
            return try await recordSharedPhotoEstimates(plan, estimates: [:])
        }
        // Received photos first, then the traveller's photos most likely to show the same moments.
        let ids = plan.targets.map(\.id) + Self.featureOrder(references: plan.references, targets: plan.targets, trip: plan.trip)
        let features = try await SharedPhotoFeatureStore.vectors(for: ids, thumbnail: thumbnailURL,
            cache: SharedPhotoFeatureStore.cacheURL(library: url), limit: featureLimit, progress: progress)
        try Task.checkCancellation()
        let pending = Set(ids).filter { features.vectors[$0] == nil && !features.missing.contains($0) }.count
        guard pending == 0 else {
            return SharedPhotoRecoveryOutcome(received: plan.targets.filter { !$0.joinsTrip }.count, estimated: 0, timesChanged: 0,
                pendingFeatures: pending)
        }
        let matcher = SharedPhotoRecovery.Matcher(references: plan.references, vectors: features.vectors, hashes: features.hashes, trip: plan.trip)
        var targets = plan.targets
        // Day or night, read from the thumbnail when two candidates of different hours need telling apart; read once per photo.
        var looks: [UUID: SharedPhotoRecovery.Light?] = [:]
        let light = { (id: UUID) -> SharedPhotoRecovery.Light? in
            if let known = looks[id] { return known }
            let look = SharedPhotoFeatureStore.light(thumbnail: self.thumbnailURL(id))
            looks[id] = .some(look)
            return look
        }
        var result = SharedPhotoRecovery.recover(targets: targets, vectors: features.vectors, hashes: features.hashes, matcher: matcher, light: light)
        // For photos in the trip no match placed, when the local model may be asked: a date on a ticket
        // or receipt narrows the days, and the model may recognise one of the trip's places of that time.
        guard let questioner else { return try await recordSharedPhotoEstimates(plan, estimates: result.estimates) }
        let readingsURL = SharedPhotoReadings.url(library: url)
        var readings = SharedPhotoReadings.load(readingsURL)
        let open = targets.indices.filter { result.estimates[targets[$0].id] == nil && targets[$0].knownTime == nil && !targets[$0].joinsTrip }
        let (extra, changed) = try await Self.askLocalModel(targets: &targets, open: open, vectors: features.vectors, matcher: matcher,
            zone: TimeZone(identifier: plan.timeZoneID) ?? .gmt, questioner: questioner, readings: &readings, limit: modelQuestions,
            thumbnail: thumbnailURL, progress: progress)
        if changed { readings.save(to: readingsURL) }
        if !extra.isEmpty || targets != plan.targets {
            result = SharedPhotoRecovery.recover(targets: targets, vectors: features.vectors, hashes: features.hashes, matcher: matcher, extra: extra,
                light: light)
        }
        try Task.checkCancellation()
        return try await recordSharedPhotoEstimates(plan, estimates: result.estimates)
    }

    /// For received photos no match placed: the date a ticket or receipt in the photo names narrows its
    /// days, and the local model may recognise one of the trip's places of that time. What each photo
    /// says and what the model answered are kept in `readings` and reused, so a photo is read once and
    /// asked about once for the same candidate places, model and features. At most `limit` new questions.
    ///
    /// A photo whose stamped time was set aside has no bound, so the model is offered the stays of the
    /// whole trip it looks most like, and its pick is kept only when it is confident and consistent
    /// with itself: asked again with the candidates in the opposite order it names the same stay, and
    /// no other offered stay at that place lies more than a day away.
    nonisolated static func askLocalModel(targets: inout [SharedPhotoRecovery.Target], open: [Int], vectors: [UUID: [Float]],
        matcher: SharedPhotoRecovery.Matcher, zone: TimeZone, questioner: SharedPhotoQuestioner, readings: inout SharedPhotoReadings,
        limit: Int, thumbnail thumbnailURL: (UUID) -> URL, width: Int = RoutingTuning.workers,
        recognize: @escaping @Sendable (Data) -> [String] = { (try? SharedPhotoPlaceChooser.recognizeText($0)) ?? [] },
        progress: (Int, Int) -> Void = { _, _ in }) async throws -> (extra: [UUID: SharedPhotoRecovery.Estimate], readingsChanged: Bool) {
        var extra: [UUID: SharedPhotoRecovery.Estimate] = [:], asked = 0, changed = false
        let questions = min(limit, open.count)
        func photoKey(_ id: UUID) -> String? {
            guard vectors[id] != nil, let key = SharedPhotoFeatureStore.key(of: thumbnailURL(id)) else { return nil }
            return "\(id.uuidString)|\(key.bytes)|\(key.modified)"
        }
        func readThumbnail(_ file: URL) -> Data? { (try? Data(contentsOf: file)).flatMap { $0.count <= 2_097_152 ? $0 : nil } }
        // The text of several photos is read at once: one piece of work on the Vision queue, spread over its own threads.
        func read(_ images: [Data]) async -> [[String]] {
            let width = width
            return (try? await SharedPhotoFeatureStore.onVisionQueue {
                ParallelWork.mapInOrder(images, width: width) { recognize($0) }
            }) ?? images.map { _ in [] }
        }
        // Read ahead: the text of the next photos still unread, `width` at a time. Whether the loop reaches a
        // photo depends on what the photos before it said, so a reading is kept (and counts as a change)
        // only when the loop arrives at its photo with the same file; the others are let go unused.
        var ahead: [Int: (photoKey: String, lines: [String])] = [:]
        func readAhead(from start: Int) async {
            var wanted: [(position: Int, photoKey: String, data: Data)] = []
            for position in open.indices.dropFirst(start) where wanted.count < width {
                let id = targets[open[position]].id
                guard ahead[position] == nil, let key = photoKey(id), readings.text[key] == nil,
                      let data = readThumbnail(thumbnailURL(id)) else { continue }
                wanted.append((position, key, data))
            }
            for (item, lines) in zip(wanted, await read(wanted.map(\.data))) { ahead[item.position] = (item.photoKey, lines) }
        }
        for (position, index) in open.enumerated() where asked < questions {
            try Task.checkCancellation()
            let id = targets[index].id
            let file = thumbnailURL(id)
            guard let vector = vectors[id], let photoKey = photoKey(id) else { continue }
            var thumbnail: Data?
            func image() -> Data? {
                if thumbnail == nil { thumbnail = readThumbnail(file) }
                return thumbnail
            }
            let lines: [String]
            if let known = readings.text[photoKey] { lines = known } else {
                if width > 1, ahead[position] == nil { await readAhead(from: position) }
                if let early = ahead.removeValue(forKey: position), early.photoKey == photoKey, image() != nil { lines = early.lines } else {
                    guard let data = image() else { continue }
                    lines = await read([data])[0]
                }
                readings.text[photoKey] = lines; changed = true
            }
            let days = SharedPhotoRecovery.ticketDays(in: lines, trip: matcher.trip, zone: zone)
            if days.count == 1 { targets[index].dayHint = days[0] }
            let wholeTrip = targets[index].detection.reasons.contains(.placeholderTime)
            guard wholeTrip || matcher.questionWindow(for: targets[index]).duration <= 4 * 86_400 else { continue }
            let candidates = matcher.placeCandidates(for: targets[index], vector: vector)
            // Over the whole trip the model, not the feature, is the judge: stays a little past "unrelated" are still shown.
            guard !candidates.isEmpty, candidates[0].distance <= (matcher.thresholds.unrelated ?? 0.6) * (wholeTrip ? 1.2 : 1) else { continue }
            let answerKey = ([photoKey] + candidates.map(\.representative.uuidString) + [questioner.model, SharedPhotoFeatureStore.algorithm]
                + (wholeTrip ? ["twice"] : [])).joined(separator: "|")
            let choice: SharedPhotoPlaceChooser.Choice
            if let known = readings.answers[answerKey] {
                choice = .init(index: known.index, confidence: known.confidence, model: questioner.model)
            } else {
                let images = candidates.compactMap { try? Data(contentsOf: thumbnailURL($0.representative)) }
                guard let data = image(), images.count == candidates.count else { continue }
                asked += 1
                progress(asked, questions)
                // No answer (the model is not running, or its answer was unreadable) is not kept: asked again next time.
                guard var answer = await questioner.ask(data, images) else { continue }
                if wholeTrip, let first = answer.index, first < candidates.count, answer.confidence >= 0.6 {
                    try Task.checkCancellation()
                    guard let second = await questioner.ask(data, images.reversed()) else { continue }
                    let same = second.index.map { candidates.count - 1 - $0 } == first && second.confidence >= 0.6
                    answer = .init(index: same ? first : nil, confidence: same ? min(answer.confidence, second.confidence) : 0, model: answer.model)
                }
                readings.answers[answerKey] = .init(index: answer.index, confidence: answer.confidence); changed = true
                choice = answer
            }
            guard let picked = choice.index, picked < candidates.count, choice.confidence >= 0.6 else { continue }
            // The same place offered from another day: the model cannot have told which day it was.
            if wholeTrip, candidates.indices.contains(where: { other in
                guard other != picked, let a = candidates[other].coordinate, let b = candidates[picked].coordinate else { return false }
                return GeoMath.distance(a, b) <= 1_500 && (candidates[other].start.timeIntervalSince(candidates[picked].end) > 86_400
                    || candidates[picked].start.timeIntervalSince(candidates[other].end) > 86_400)
            }) { continue }
            guard let estimate = SharedPhotoRecovery.modelEstimate(candidates[picked], confidence: choice.confidence, matcher: matcher) else { continue }
            extra[id] = estimate
        }
        return (extra, changed)
    }
}
