import Foundation

/// Photos of a trip whose recorded time a tool stamped when they were saved (`PlaceholderTimeDetector`)
/// are kept out of the trip's clock: an appended clock revision sets the recorded time aside, so the
/// photo has no time. It is then no route point, no reference for another photo's time zone, time or
/// position, no evidence for a move, and sits on no day; the trip shows it as a photo whose time is
/// not known until an estimate or the owner gives it one. The original file and its recorded
/// metadata are never changed, and any time the owner sets takes the photo out again.
extension LibrarySession {
    /// The start of every clock revision reason this rule writes.
    public static let placeholderTimeReason = "저장할 때 붙은 시각이라 촬영 시각으로 쓰지 않습니다."

    /// Whether a clock revision is one a rule of the app wrote and may replace: none, an assumed time
    /// zone, a withdrawn received-photo estimate, or this rule's own withdrawal.
    static func isRuleOwnedClock(_ revision: ClockRevision?) -> Bool {
        guard let revision else { return true }
        if revision.reason.hasPrefix(assumedZoneReason) { return true }
        if revision.reason.hasPrefix(sharedPhotoTimeReason) { return revision.parameters == nil }
        return revision.reason.hasPrefix(placeholderTimeReason) && revision.parameters?.setsRecordedTimeAside != true
            && revision.parameters?.isEstimate != true
    }

    /// The trip's photos whose recorded time is a placeholder, whatever was decided about them since:
    /// those in a run among the trip's photos, and those in a run of another trip that holds them too.
    /// The set-aside is the photo's clock, one for the whole library, so trips that share a photo
    /// must agree about it; otherwise each would undo the other's revision.
    func placeholderTimePhotoIDs(in trip: TravelTrip, photos: [PhotoRecord]) throws -> Set<UUID> {
        let members = Set(trip.photoIDs)
        var flagged = PlaceholderTimeDetector.photoIDs(in: photos.filter { members.contains($0.id) })
        var latest: [UUID: TravelTrip] = [:]
        for revision in try database.latestTripRevisions() where revision.removedAt == nil { latest[revision.trip.id] = revision.trip }
        for other in latest.values where other.id != trip.id && !members.isDisjoint(with: other.photoIDs) {
            let theirs = Set(other.photoIDs)
            flagged.formUnion(PlaceholderTimeDetector.photoIDs(in: photos.filter { theirs.contains($0.id) }).intersection(members))
        }
        return flagged
    }

    /// Sets aside the placeholder times of the trip's photos, and gives back the time of a photo set
    /// aside earlier that no longer stands in a run, also when an estimate has placed it since (the
    /// estimate was for a photo without a time). A photo with a time the owner set, or a flagged one
    /// with an estimate, is left alone. Returns how many clock revisions were written.
    @discardableResult public func setAsidePlaceholderTimes(tripID: UUID) throws -> Int {
        guard let trip = try database.latestTripRevision(tripID: tripID)?.trip else { return 0 }
        let members = Set(trip.photoIDs)
        let everyPhoto = try database.photos()
        let photos = everyPhoto.filter { members.contains($0.id) }
        let flagged = try placeholderTimePhotoIDs(in: trip, photos: everyPhoto)
        let history = try database.entities("clockRevision", as: ClockRevision.self)
        // With a clock record or the trip unreadable this pass could undo a time the owner set: it waits.
        guard !database.leftOutRows(of: "clockRevision", "tripRevision") else { return 0 }
        var latest: [UUID: ClockRevision] = [:], byID: [UUID: ClockRevision] = [:]
        for revision in history { latest[revision.photoID] = revision; byID[revision.id] = revision }
        let now = Date()
        var written: [ClockRevision] = []
        for photo in photos {
            let current = latest[photo.id]
            if flagged.contains(photo.id) {
                guard Self.isRuleOwnedClock(current) else { continue }
                written.append(ClockRevision(id: UUID(), photoID: photo.id, parameters: ClockParameters(recordedTimeSetAside: true),
                    createdAt: now, reason: Self.placeholderTimeReason + " 1초 간격으로 이어진 사진 묶음입니다.", supersedesID: current?.id))
            } else if let current {
                // Set aside, or estimated on top of a set-aside time: the newest revision under the estimates says which.
                var under: ClockRevision? = current
                while let candidate = under, candidate.parameters?.isEstimate == true { under = candidate.supersedesID.flatMap { byID[$0] } }
                guard let under, under.parameters?.setsRecordedTimeAside == true else { continue }
                // Back to what was there before this rule and any estimate on top of it.
                var previous = under.supersedesID.flatMap { byID[$0] }
                while let candidate = previous, candidate.parameters?.setsRecordedTimeAside == true || isSharedPhotoEstimate(candidate) {
                    previous = candidate.supersedesID.flatMap { byID[$0] }
                }
                written.append(ClockRevision(id: UUID(), photoID: photo.id, parameters: previous?.parameters, createdAt: now,
                    reason: Self.placeholderTimeReason + " 다시 확인해 기록된 시각으로 되돌렸습니다.", supersedesID: current.id))
            }
        }
        guard !written.isEmpty else { return 0 }
        snapshotBeforeAutomaticRewrite("placeholder times")
        try database.execute("BEGIN IMMEDIATE")
        do {
            for revision in written { try database.insert(revision, id: revision.id, kind: "clockRevision") }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return written.count
    }
}
