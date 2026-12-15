import Foundation

public enum PhotoMetadataSuggestionScope: Sendable {
    case all
    case day(TripRecallDay)
    case undated, simultaneousCameras, repeatedCameraBrackets

    func includes(_ time: Date?) -> Bool {
        switch self {
        case .all, .simultaneousCameras, .repeatedCameraBrackets: true
        case .day(let day): time.map(day.contains) ?? false
        case .undated: time == nil
        }
    }
}

extension LibrarySession {
    public func photoMetadataReviewHistory(tripID: UUID) throws -> [PhotoMetadataReviewRevision] {
        try database.entities("photoMetadataReview", as: PhotoMetadataReviewRevision.self).filter { $0.suggestion.tripID == tripID }
    }
    /// Metadata-only queue. Missing clocks are retained without assigning them a
    /// filename/date-derived time. Visual comparison is a separate explicit action.
    public func photoMetadataSuggestions(tripID: UUID, scope: PhotoMetadataSuggestionScope = .all) throws -> [PhotoMetadataSuggestion] {
        try photoMetadataSuggestions(tripID: tripID, scope: scope, focusedPhotoID: nil)
    }

    private func photoMetadataSuggestions(tripID: UUID, scope: PhotoMetadataSuggestionScope,
        focusedPhotoID: UUID?) throws -> [PhotoMetadataSuggestion] {
        try database.execute("BEGIN DEFERRED")
        do {
            let workspace = try readOnlyPreviewWorkspace(tripID: tripID)
            guard !workspace.isHistorical else { throw AIPhotoError.staleInput }
            let members = Set(workspace.photos.map(\.id))
            let facts = try readPhotoSimilarityFacts(ids: members)
            if let focusedPhotoID, facts[focusedPhotoID] == nil { throw AIPhotoError.invalidContext }
            let value = try readPhotoMetadataSuggestions(workspace, members: members, facts: facts, scope: scope,
                focus: focusedPhotoID.map { [$0] }, manualFallback: focusedPhotoID != nil)
            try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    /// `suggestion` of each photo, the photos' suggestions in their order. Each photo's suggestion is a
    /// function of the indexes built before, so many photos are worked on side by side in runs; a few
    /// stay on the calling thread. The error thrown is the first photo's in order, as one pass gives.
    static func eachPhotoSideBySide(_ photos: [PhotoSimilarityFacts], width: Int = RoutingTuning.workers,
                                    _ suggestion: (PhotoSimilarityFacts) throws -> PhotoMetadataSuggestion?) throws -> [PhotoMetadataSuggestion] {
        let width = photos.count < 256 ? 1 : width
        let run = max(64, photos.count / (max(1, width) * 4) + 1)
        return try ParallelWork.orderedMap(Array(stride(from: 0, to: photos.count, by: run)), width: width) { start in
            try photos[start..<min(start + run, photos.count)].compactMap(suggestion)
        }.flatMap { $0 }
    }

    /// The caller holds the read transaction. Keep all neighboring photos as evidence,
    /// even when only a few targets should appear in the results.
    func readPhotoMetadataSuggestions(_ workspace: TripWorkspace, members: Set<UUID>, facts: [UUID: PhotoSimilarityFacts],
        scope: PhotoMetadataSuggestionScope, focus: Set<UUID>?, manualFallback: Bool) throws -> [PhotoMetadataSuggestion] {
        func includes(_ fact: PhotoSimilarityFacts) -> Bool {
            (focus?.contains(fact.photoID) ?? true) && scope.includes(fact.time)
        }
        let timed = if case .undated = scope { [PhotoSimilarityFacts]() } else {
            facts.values.filter { $0.time != nil }.sorted {
            $0.time == $1.time ? $0.photoID.uuidString < $1.photoID.uuidString : $0.time! < $1.time!
            }
        }
        let comparisons = try SimultaneousCameraIndex(facts)
        var result: [PhotoMetadataSuggestion] = []
        var fused = Set<UUID>()
        if case .simultaneousCameras = scope {} else if case .repeatedCameraBrackets = scope {} else {
            // A linked camera that kept writing one old position while another camera moved on: each such
            // photo is offered the position the moving camera implies for its moment.
            do {
                let proposed = Set<UUID>()
                let byID = Dictionary(uniqueKeysWithValues: timed.map { ($0.photoID, $0) })
                let fixes = timed.compactMap { fact -> PhotoFixFusion.Fix? in
                    guard fact.locationBasis == .embedded, let coordinate = fact.coordinate, let time = fact.time else { return nil }
                    return .init(id: fact.photoID, time: time, coordinate: coordinate, camera: fact.camera ?? "",
                        accuracyMeters: fact.metadata.horizontalPositioningErrorMeters)
                }
                // A position the device recorded as a rough guess: offered the precise reading nearest
                // in time when that reading lies inside the stated error, otherwise only pointed out.
                var coarse = Set<UUID>()
                for guess in PhotoFixFusion.coarseFixes(fixes) {
                    try Task.checkCancellation()
                    guard let target = byID[guess.id], includes(target) else { continue }
                    let witnesses = [guess.before, guess.after].compactMap { $0.flatMap { byID[$0] } }
                    let references = witnesses.map(\.metadataReference)
                    struct Identity: Encodable {
                        let revision: UUID, method: String
                        let target: PhotoMetadataSuggestion.Reference, references: [PhotoMetadataSuggestion.Reference]
                    }
                    let identity = Identity(revision: workspace.revision.id, method: PhotoMetadataSuggestion.coarseFixMethod,
                        target: target.metadataReference, references: references)
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                    let stated = guess.accuracyMeters >= 10_000 ? "\(Int(guess.accuracyMeters / 1000))km" : String(format: "%.1fkm", guess.accuracyMeters / 1000)
                    result.append(.init(id: FileDigest.sha256(try encoder.encode(identity)), tripID: workspace.revision.trip.id,
                        tripRevisionID: workspace.revision.id, target: identity.target, references: references, issue: .suspectLocation,
                        proposedCoordinate: guess.estimate, radiusMeters: guess.estimate == nil ? nil : guess.radiusMeters,
                        earliestReferenceTime: witnesses.compactMap(\.time).min(), latestReferenceTime: witnesses.compactMap(\.time).max(),
                        similarityResultID: nil,
                        reasons: ["기기가 이 위치의 오차를 약 \(stated)로 기록했습니다. 위성 위치를 잡기 전에 기지국 등으로 어림한 위치여서 지도 동선에서는 뺐습니다.",
                                  guess.estimate == nil ? "앞뒤 한 시간 안에 이 오차 범위에 드는 정확한 위치 기록이 없어 위치는 제안하지 않습니다."
                                      : "제안 위치는 앞뒤 한 시간 안에 찍힌, 오차가 작은 사진의 위치입니다. 기록된 오차 범위 안에 있습니다."],
                        method: identity.method))
                    coarse.insert(guess.id)
                }
                // A single reading the same device could not have reached and come back from.
                for spike in PhotoFixFusion.spikes(fixes) {
                    try Task.checkCancellation()
                    guard let target = byID[spike.id], includes(target), let before = byID[spike.before], let after = byID[spike.after] else { continue }
                    let references = [before, after].map(\.metadataReference)
                    struct Identity: Encodable {
                        let revision: UUID, method: String
                        let target: PhotoMetadataSuggestion.Reference, references: [PhotoMetadataSuggestion.Reference]
                    }
                    let identity = Identity(revision: workspace.revision.id,
                        method: spike.kind == .excursion ? PhotoMetadataSuggestion.briefExcursionMethod : PhotoMetadataSuggestion.spikeFixMethod,
                        target: target.metadataReference, references: references)
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                    let far = spike.offsetMeters >= 1000 ? String(format: "%.1fkm", spike.offsetMeters / 1000) : "\(Int(spike.offsetMeters))m"
                    result.append(.init(id: FileDigest.sha256(try encoder.encode(identity)), tripID: workspace.revision.trip.id,
                        tripRevisionID: workspace.revision.id, target: identity.target, references: references, issue: .suspectLocation,
                        proposedCoordinate: spike.estimate, radiusMeters: spike.radiusMeters,
                        earliestReferenceTime: before.time, latestReferenceTime: after.time, similarityResultID: nil,
                        reasons: [spike.kind == .excursion
                                      ? "같은 기기로 바로 앞뒤에 찍은 사진은 서로 가까운데, 이 사진만 약 \(far) 떨어져 있고 앞뒤 사진이 몇 분 안에 찍혔습니다. 차로 다녀올 수는 있는 거리지만 앞뒤 사진과 맞지 않는 한 번의 위치로 보고 지도 동선에서는 뺐습니다."
                                      : "같은 기기로 바로 앞뒤에 찍은 사진은 서로 가까운데, 이 사진만 약 \(far) 떨어져 있습니다. 그 사이 시간에 다녀올 수 없는 거리여서 지도 동선에서는 뺐습니다.",
                                  "제안 위치는 앞뒤 사진 사이에서 이 사진의 촬영 시각에 해당하는 지점입니다."],
                        method: identity.method))
                    coarse.insert(spike.id)
                }
                for stale in PhotoFixFusion.staleFixes(fixes) {
                    try Task.checkCancellation()
                    guard let target = byID[stale.id], includes(target), !proposed.contains(stale.id), !coarse.contains(stale.id) else { continue }
                    let witnesses = [stale.before, stale.after].compactMap { $0.flatMap { byID[$0] } }
                    let references = witnesses.map(\.metadataReference)
                    struct Identity: Encodable {
                        let revision: UUID, method: String
                        let target: PhotoMetadataSuggestion.Reference, references: [PhotoMetadataSuggestion.Reference]
                    }
                    let identity = Identity(revision: workspace.revision.id, method: PhotoMetadataSuggestion.frozenFixMethod,
                        target: target.metadataReference, references: references)
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
                    let camera = target.camera?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let other = witnesses.first?.camera?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    result.append(.init(id: FileDigest.sha256(try encoder.encode(identity)), tripID: workspace.revision.trip.id,
                        tripRevisionID: workspace.revision.id, target: identity.target, references: references, issue: .suspectLocation,
                        proposedCoordinate: stale.estimate, radiusMeters: stale.radiusMeters,
                        earliestReferenceTime: witnesses.compactMap(\.time).min(), latestReferenceTime: witnesses.compactMap(\.time).max(),
                        similarityResultID: nil,
                        reasons: ["\(camera.isEmpty ? "이 카메라" : camera)가 같은 좌표를 사진 \(stale.runCount)장, \(Int(stale.runSeconds / 60))분 동안 그대로 기록했습니다. 그동안 \(other.isEmpty ? "다른 카메라" : other)의 사진은 계속 이동했습니다.",
                                  "같은 시각 앞뒤로 찍힌 다른 카메라 사진의 위치에서 약 \(Int(stale.offsetMeters))m 떨어져 있어 지도 동선에서는 뺐습니다. 제안 위치는 그 앞뒤 사진 사이에서 이 사진의 촬영 시각에 해당하는 지점입니다."],
                        method: identity.method))
                }
            }
            fused = Set(result.map(\.target.photoID))
        }
        let fusedPhotos = fused
        result += try Self.eachPhotoSideBySide(timed) { fact in
            try Task.checkCancellation()
            return includes(fact) && !fusedPhotos.contains(fact.photoID) ? comparisons.suggestion(for: fact.photoID, revision: workspace.revision) : nil
        }
        if case .simultaneousCameras = scope { return result }
        let simultaneous = Set(result.map(\.target.photoID))
        let brackets = try timed.isEmpty ? nil : RepeatedFixBracketIndex(facts, timed: timed)
        if let brackets {
            result += try Self.eachPhotoSideBySide(timed.filter { includes($0) && !simultaneous.contains($0.photoID) }) { fact in
                try Task.checkCancellation()
                return try brackets.suggestion(for: fact, revision: workspace.revision)
            }
        }
        if case .repeatedCameraBrackets = scope {
            return result.filter { $0.repeatedBracketRun != nil }
        }
        let compared = Set(result.map(\.target.photoID))
        // Unlocated photos do not provide spatial evidence or block nearby
        // references. Never skip a located photo to find a better match.
        var following = [Int?](repeating: nil, count: timed.count)
        var nextLocated: Int?
        for index in timed.indices.reversed() {
            following[index] = nextLocated
            if timed[index].coordinate != nil { nextLocated = index }
        }
        var previousLocated: Int?
        for (index, target) in timed.enumerated() {
            try Task.checkCancellation()
            let preceding = previousLocated
            if target.coordinate != nil { previousLocated = index }
            guard includes(target), !compared.contains(target.photoID), brackets?.hasRun(target.photoID) != true, let preceding, let succeeding = following[index],
                  let beforeTime = timed[preceding].time, let time = target.time, let afterTime = timed[succeeding].time,
                  beforeTime < time, time < afterTime, afterTime.timeIntervalSince(beforeTime) <= 15 * 60,
                  let before = timed[preceding].coordinate, let after = timed[succeeding].coordinate else { continue }
            let references = [timed[preceding], timed[succeeding]]
            if Self.movingPhotoGPSConflict(target, between: references[0], and: references[1]) {
                result.append(try makeMetadataSuggestion(workspace: workspace, memberPhotoIDs: members, target: target,
                    references: references, similarityResultID: nil, movingConflict: true))
                continue
            }
            guard GeoMath.distance(before, after) <= 150 else { continue }
            let missing = target.coordinate == nil
            let suspect = target.coordinate.map { GeoMath.distance($0, before) > 500 && GeoMath.distance($0, after) > 500 } ?? false
            if missing || suspect {
                result.append(try makeMetadataSuggestion(workspace: workspace, memberPhotoIDs: members, target: target,
                    references: [timed[preceding], timed[succeeding]], similarityResultID: nil, contextFacts: facts, bracketIndex: brackets))
            }
        }
        let alreadyProposed = Set(result.map { $0.target.photoID })
        let needsConflictScan = !timed.isEmpty && !(focus?.isSubset(of: alreadyProposed) ?? false)
        let conflictBoundaries: Set<UUID> = !needsConflictScan ? [] : Set(try RecallAirClockConflict.detect(in: workspace)
            .flatMap { [$0.earlier, $0.later] }.compactMap(Self.embeddedConflictPhotoID))
        let conflictPhotoIDs = Self.photosSharingConflictedFix(in: timed, conflicts: conflictBoundaries)
        for (index, target) in timed.enumerated()
            where includes(target) && conflictPhotoIDs.contains(target.photoID) && !alreadyProposed.contains(target.photoID) {
            try Task.checkCancellation()
            guard brackets?.hasRun(target.photoID) != true, let references = Self.repeatedGPSReferences(in: timed, at: index) else { continue }
            result.append(try makeMetadataSuggestion(workspace: workspace, memberPhotoIDs: members, target: target,
                references: references, similarityResultID: nil, contextFacts: facts, bracketIndex: brackets))
        }
        // A photo the route leaves out because nobody could have gone that far and back between its
        // neighbours is not just dropped: it is offered here with the neighbours' place, so the owner
        // can move it there, correct its time, or leave it as someone else's picture.
        let located = timed.filter { $0.coordinate != nil }
        // Runs after the closer comparisons, and only for photos none of them already explains.
        let taken = Set(result.map(\.target.photoID))
        for excursion in RecallConnectorBuilder.impossibleExcursions(located.map { .init(time: $0.time!, coordinate: $0.coordinate!) }) {
            try Task.checkCancellation()
            let target = located[excursion.index], before = located[excursion.before], after = located[excursion.after]
            guard includes(target), !taken.contains(target.photoID), brackets?.hasRun(target.photoID) != true,
                  let place = before.coordinate, let next = after.coordinate else { continue }
            // The same camera cannot be in two places, so its photo gets the neighbours' place as a
            // proposal. A different camera far away is probably another person's picture: it is shown
            // for the owner to decide, without proposing to move it.
            let model = target.camera?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let sameCamera = !model.isEmpty && [before.camera, after.camera].contains { $0?.trimmingCharacters(in: .whitespacesAndNewlines) == model }
            let references = [before.metadataReference, after.metadataReference]
            struct Identity: Encodable {
                let revision: UUID, method: String
                let target: PhotoMetadataSuggestion.Reference, references: [PhotoMetadataSuggestion.Reference]
            }
            let identity = Identity(revision: workspace.revision.id, method: PhotoMetadataSuggestion.impossibleExcursionMethod,
                target: target.metadataReference, references: references)
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            let minutes = Int(after.time!.timeIntervalSince(before.time!) / 60)
            result.append(.init(id: FileDigest.sha256(try encoder.encode(identity)), tripID: workspace.revision.trip.id,
                tripRevisionID: workspace.revision.id, target: identity.target, references: references, issue: .suspectLocation,
                proposedCoordinate: sameCamera ? place : nil, radiusMeters: sameCamera ? max(250, GeoMath.distance(place, next)) : nil,
                earliestReferenceTime: before.time, latestReferenceTime: after.time, similarityResultID: nil,
                reasons: ["이 사진의 위치는 바로 앞뒤 사진에서 약 \(Int(excursion.meters / 1000))km 떨어져 있습니다. 앞뒤 사진 사이는 \(minutes)분이라 그 사이에 다녀올 수 없는 거리여서 지도 동선에서는 뺐습니다.",
                          sameCamera
                            ? "같은 카메라의 앞뒤 사진과 위치가 맞지 않습니다. 위치 또는 촬영 시각이 잘못 기록됐을 수 있습니다. 앞뒤 사진의 장소로 옮기거나 촬영 시각을 고칠 수 있습니다."
                            : "앞뒤 사진과 다른 카메라(\(model.isEmpty ? "기종 미확인" : model))로 찍었습니다. 다른 사람이 보낸 사진일 가능성이 높아 위치를 옮기자고 제안하지 않습니다. 이 여행에서 찍은 사진이면 위치나 촬영 시각을 직접 고치세요."],
                method: identity.method))
        }
        let existing = Set(result.map { $0.target.photoID })
        let fallback = focus.map { $0.compactMap { facts[$0] } }
            ?? facts.values.sorted(by: { $0.photoID.uuidString < $1.photoID.uuidString })
        let unexplained = fallback.filter { fact in
            includes(fact) && !existing.contains(fact.photoID) && (manualFallback || fact.time == nil || fact.coordinate == nil)
        }
        // A photo without references reads nothing from the library: their suggestions are made in runs
        // side by side and joined in order.
        let run = max(16, unexplained.count / (RoutingTuning.workers * 4) + 1)
        result += try ParallelWork.orderedMap(Array(stride(from: 0, to: unexplained.count, by: run)), observesTask: false) { first -> [PhotoMetadataSuggestion] in
            try unexplained[first..<min(first + run, unexplained.count)].map { fact in
                try Self.referencelessMetadataSuggestion(workspace: workspace, memberPhotoIDs: members, target: fact)
            }
        }.flatMap { $0 }
        return result.sorted { a, b in
            if a.issue == .suspectLocation && b.issue != .suspectLocation { return true }
            if b.issue == .suspectLocation && a.issue != .suspectLocation { return false }
            let first = a.target.time ?? .distantFuture, second = b.target.time ?? .distantFuture
            return first == second ? a.id < b.id : first < second
        }
    }

    /// Opens the same suggestion as the queue, or a manual review when no
    /// candidate has enough evidence.
    public func photoMetadataReviewTarget(tripID: UUID, photoID: UUID) throws -> PhotoMetadataSuggestion {
        guard let result = try photoMetadataSuggestions(tripID: tripID, scope: .all, focusedPhotoID: photoID).first else {
            throw AIPhotoError.invalidContext
        }
        return result
    }

    /// The caller chooses visually related references from a validated result;
    /// rank alone never chooses a target's coordinates or timestamp.
    public func proposePhotoMetadataFromSimilarity(tripID: UUID, resultID: UUID,
        referenceIDs: Set<UUID>) throws -> PhotoMetadataSuggestion {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try validatePhotoSimilarityResult(resultID: resultID)
            let scope = try photoSimilarityScope(jobID: result.jobID)
            let workspace = try tripWorkspace(tripID: tripID)
            let members = Set(workspace.photos.map(\.id))
            guard (1...8).contains(referenceIDs.count), referenceIDs.isSubset(of: Set(result.matches.map(\.id))),
                  Set([scope.target.id] + Array(referenceIDs)).isSubset(of: members) else {
                throw AIPhotoError.invalidContext
            }
            let facts = try readPhotoSimilarityFacts(ids: referenceIDs.union([scope.target.id]))
            guard let target = facts[scope.target.id] else { throw AIPhotoError.staleInput }
            let value = try makeMetadataSuggestion(workspace: workspace, memberPhotoIDs: members, target: target,
                references: referenceIDs.sorted { $0.uuidString < $1.uuidString }.compactMap { facts[$0] }, similarityResultID: resultID)
            try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    @discardableResult public func reviewPhotoMetadataSuggestion(_ suggestion: PhotoMetadataSuggestion,
        decision: PhotoMetadataReviewRevision.Decision, placeName: String, applyLocation: Bool,
        reportedTime: Date?, displayTimeZoneID: String, reason: String,
        coordinateOverride: GeoCoordinate? = nil, radiusMetersOverride: Double? = nil,
        mapPlace: PhotoMapPlaceReference? = nil) throws -> PhotoMetadataReviewRevision {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let areaOnly = mapPlace?.isArea == true
        guard decision != .restore, !reason.isEmpty, reason.count <= 4000, TimeZone(identifier: displayTimeZoneID) != nil,
              applyLocation || (coordinateOverride == nil && radiusMetersOverride == nil),
              mapPlace == nil || (decision == .apply &&
                (areaOnly ? (!applyLocation && reportedTime == nil) :
                    (applyLocation && (coordinateOverride == nil || coordinateOverride == mapPlace?.coordinate)))) else {
            throw AIPhotoError.invalidContext
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try tripWorkspace(tripID: suggestion.tripID)
            guard workspace.revision.id == suggestion.tripRevisionID, !workspace.isHistorical else { throw AIPhotoError.staleInput }
            let ids = Set([suggestion.target.photoID] + suggestion.references.map(\.photoID))
            let members = Set(workspace.photos.map(\.id))
            guard ids.isSubset(of: members) else { throw AIPhotoError.staleInput }
            let facts = try readPhotoSimilarityFacts(ids: ids)
            guard let target = facts[suggestion.target.photoID] else { throw AIPhotoError.staleInput }
            if let id = suggestion.similarityResultID {
                let result = try validatePhotoSimilarityResult(resultID: id)
                guard Set(suggestion.references.map(\.photoID)).isSubset(of: Set(result.matches.map(\.id))),
                      try photoSimilarityScope(jobID: result.jobID).target.id == target.photoID else { throw AIPhotoError.staleInput }
            }
            let moving = suggestion.isMovingGPSConflict
            if moving {
                // A newly located intervening photo invalidates the old bracket,
                // even if neither stored reference itself has changed.
                let located = try readPhotoSimilarityFacts(ids: members).values.filter { $0.time != nil && $0.coordinate != nil }
                    .sorted { $0.time == $1.time ? $0.photoID.uuidString < $1.photoID.uuidString : $0.time! < $1.time! }
                guard let i = located.firstIndex(where: { $0.photoID == target.photoID }), i > 0, i + 1 < located.count,
                      Set([located[i-1].photoID, located[i+1].photoID]) == Set(suggestion.references.map(\.photoID)),
                      Self.movingPhotoGPSConflict(target, between: located[i-1], and: located[i+1])
                else { throw AIPhotoError.staleInput }
            }
            // An excursion suggestion is rebuilt the way the queue built it, from the whole trip,
            // so a change in the neighbouring photos makes the saved one stale.
            let isExcursion = [PhotoMetadataSuggestion.impossibleExcursionMethod, PhotoMetadataSuggestion.frozenFixMethod, PhotoMetadataSuggestion.coarseFixMethod, PhotoMetadataSuggestion.spikeFixMethod,
                               PhotoMetadataSuggestion.briefExcursionMethod].contains(suggestion.method)
            let excursion: PhotoMetadataSuggestion? = !isExcursion ? nil :
                try readPhotoMetadataSuggestions(workspace, members: members, facts: try readPhotoSimilarityFacts(ids: members),
                    scope: .all, focus: [target.photoID], manualFallback: false).first { $0.target.photoID == target.photoID }
            if isExcursion, excursion == nil { throw AIPhotoError.staleInput }
            let comparison: PhotoMetadataSuggestion?
            if !isExcursion, suggestion.similarityResultID == nil, target.timeBasis == .embedded, target.locationBasis == .embedded {
                // Rebuild from current trip members, including newly discovered competing fixes and neighbors.
                let all = try readPhotoSimilarityFacts(ids: members)
                if let same = try SimultaneousCameraIndex(all).suggestion(for: target.photoID, revision: workspace.revision) {
                    comparison = same
                } else {
                    let timed = all.values.filter { $0.time != nil }.sorted {
                        $0.time == $1.time ? $0.photoID.uuidString < $1.photoID.uuidString : $0.time! < $1.time!
                    }
                    let brackets = try RepeatedFixBracketIndex(all, timed: timed)
                    comparison = try brackets.suggestion(for: target, revision: workspace.revision)
                    if comparison == nil, brackets.hasRun(target.photoID), !suggestion.references.isEmpty {
                        throw AIPhotoError.staleInput
                    }
                }
            } else { comparison = nil }
            let fresh = try excursion ?? comparison ?? makeMetadataSuggestion(workspace: workspace, memberPhotoIDs: members, target: target,
                references: suggestion.references.compactMap { facts[$0.photoID] }, similarityResultID: suggestion.similarityResultID,
                movingConflict: moving)
            guard fresh == suggestion else { throw AIPhotoError.staleInput }
            var clockID: UUID?, locationID: UUID?
            if decision == .apply {
                guard applyLocation || reportedTime != nil || areaOnly else { throw LibraryError.temporal(String(localized: "적용할 장소 또는 직접 확인한 시각을 선택하세요.")) }
                let id = UUID()
                if let reportedTime {
                    let parameters = ClockParameters(timeZoneID: displayTimeZoneID, reportedCaptureTime: reportedTime)
                    guard let photo = try database.photo(id: target.photoID),
                          try CameraClock.resolve(photo.metadata, parameters: parameters).corrected == reportedTime else { throw AIPhotoError.staleInput }
                    let clock = ClockRevision(id: UUID(), photoID: target.photoID, parameters: parameters, createdAt: Date(),
                        reason: reason + " · 사진 보정 검토 \(id)", supersedesID: target.clockRevisionID)
                    try database.insert(clock, id: clock.id, kind: "clockRevision"); clockID = clock.id
                }
                if applyLocation || areaOnly {
                    let coordinate = areaOnly ? nil : (mapPlace?.coordinate ?? coordinateOverride ?? fresh.proposedCoordinate)
                    let radius = areaOnly ? nil : (radiusMetersOverride ?? fresh.radiusMeters ?? (mapPlace == nil ? nil : 250))
                    guard (areaOnly || (coordinate != nil && radius != nil)),
                          let photo = try database.photo(id: target.photoID) else { throw AIPhotoError.invalidContext }
                    if mapPlace == nil, let minimum = fresh.minimumRadiusKeepingSuggestion(at: coordinate),
                       let radius, radius < minimum {
                        throw LibraryError.temporal(String(localized: "기준 사진의 제안 위치를 그대로 쓰려면 제안된 범위를 유지하세요. 더 정확한 근거가 있다면 지도에서 확인한 지점을 선택하세요."))
                    }
                    if let mapPlace { try verifyPhotoMapPlaceReferences([mapPlace]) }
                    let basis = areaOnly ? "지도 구역 이름만 연결" : mapPlace != nil ? "지도 자료의 지점으로 직접 보정" :
                        coordinateOverride == nil ? "이웃/유사 사진 기반으로 연결한 추정 장소" : "사용자가 지도 핀으로 지정한 장소"
                    let anchor = try ManualPhotoAnchor(placeName: mapPlace?.name ?? placeName, coordinate: coordinate, radiusMeters: radius,
                        reason: "\(reason) · \(basis) · 검토 \(id)", originalSHA256: photo.contentDigest, mapPlace: mapPlace)
                    let location = PhotoLocationRevision(id: UUID(), photoID: target.photoID, estimate: nil, correctedTime: nil,
                        clockRevisionID: clockID ?? target.clockRevisionID, createdAt: Date(), reason: anchor.reason,
                        supersedesID: target.locationRevisionID, manualAnchor: anchor, placeAssociationOnly: areaOnly ? true : nil)
                    try database.insert(location, id: location.id, kind: "locationRevision"); locationID = location.id
                }
                let value = try saveMetadataReview(id: id, suggestion: fresh, decision: decision, reason: reason, locationID: locationID, clockID: clockID)
                try Task.checkCancellation(); try database.execute("COMMIT"); return value
            }
            guard !applyLocation, reportedTime == nil, coordinateOverride == nil, radiusMetersOverride == nil else { throw AIPhotoError.invalidContext }
            let value = try saveMetadataReview(id: UUID(), suggestion: fresh, decision: decision, reason: reason, locationID: nil, clockID: nil)
            try Task.checkCancellation(); try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func saveMetadataReview(id: UUID, suggestion: PhotoMetadataSuggestion, decision: PhotoMetadataReviewRevision.Decision,
        reason: String, locationID: UUID?, clockID: UUID?) throws -> PhotoMetadataReviewRevision {
        let history = try photoMetadataReviewHistory(tripID: suggestion.tripID)
        let value = PhotoMetadataReviewRevision(id: id, suggestion: suggestion, decision: decision, reason: reason,
            locationRevisionID: locationID, clockRevisionID: clockID, createdAt: Date(),
            supersedesID: history.last(where: { $0.suggestion.id == suggestion.id })?.id)
        try database.insert(value, id: value.id, kind: "photoMetadataReview"); return value
    }

    /// Applies the reviewed area without changing capture times or EXIF. All
    /// selected photos commit together, or none do if the preview is stale.
    public func applyPhotoPlaceReviewGroup(_ group: PhotoPlaceReviewGroup, selectedPhotoIDs: Set<UUID>,
        placeName: String, reason: String) throws -> [PhotoMetadataReviewRevision] {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let placeName = placeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = group.members[0]
        guard !selectedPhotoIDs.isEmpty, selectedPhotoIDs.isSubset(of: Set(group.members.map(\.target.photoID))),
              !reason.isEmpty, reason.count <= 3900, !placeName.isEmpty else { throw AIPhotoError.invalidContext }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let workspace = try tripWorkspace(tripID: first.tripID)
            let members = Set(workspace.photos.map(\.id))
            guard workspace.revision.id == first.tripRevisionID, !workspace.isHistorical,
                  Set(group.members.map(\.target.photoID) + group.references.map(\.photoID)).isSubset(of: members)
            else { throw AIPhotoError.staleInput }
            let facts = try readPhotoSimilarityFacts(ids: members)
            let references = group.references.compactMap { facts[$0.photoID] }.sorted {
                ($0.time ?? .distantFuture) < ($1.time ?? .distantFuture)
            }
            guard references.count == 2, let before = references.first, let after = references.last,
                  let start = before.time, let end = after.time, start < end, end.timeIntervalSince(start) <= 900,
                  let a = before.coordinate, let b = after.coordinate, GeoMath.distance(a, b) <= 150,
                  !facts.values.contains(where: { fact in
                      fact.coordinate != nil && (fact.time.map { start < $0 && $0 < end } ?? false)
                  })
            else { throw AIPhotoError.staleInput }
            let photos = Dictionary(uniqueKeysWithValues: try database.photos()
                .filter { selectedPhotoIDs.contains($0.id) }.map { ($0.id, $0) })
            var reviews: [PhotoMetadataReviewRevision] = []
            for item in group.members where selectedPhotoIDs.contains(item.target.photoID) {
                try Task.checkCancellation()
                guard let target = facts[item.target.photoID], let photo = photos[target.photoID], target.coordinate == nil,
                      let time = target.time, start < time && time < end else { throw AIPhotoError.staleInput }
                let fresh = try makeMetadataSuggestion(workspace: workspace, memberPhotoIDs: members,
                    target: target, references: references, similarityResultID: nil)
                guard fresh == item, let coordinate = fresh.proposedCoordinate, let radius = fresh.radiusMeters else {
                    throw AIPhotoError.staleInput
                }
                let id = UUID()
                let anchor = try ManualPhotoAnchor(placeName: placeName, coordinate: coordinate, radiusMeters: radius,
                    reason: "\(reason) · 앞뒤 기준 사진을 비교한 장소 묶음 · 검토 \(id)", originalSHA256: photo.contentDigest)
                let location = PhotoLocationRevision(id: UUID(), photoID: target.photoID, estimate: nil, correctedTime: nil,
                    clockRevisionID: target.clockRevisionID, createdAt: Date(), reason: anchor.reason,
                    supersedesID: target.locationRevisionID, manualAnchor: anchor)
                try database.insert(location, id: location.id, kind: "locationRevision")
                reviews.append(try saveMetadataReview(id: id, suggestion: fresh, decision: .apply,
                    reason: reason, locationID: location.id, clockID: nil))
            }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return reviews
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func makeMetadataSuggestion(workspace: TripWorkspace, memberPhotoIDs: Set<UUID>, target: PhotoSimilarityFacts,
        references: [PhotoSimilarityFacts], similarityResultID: UUID?, movingConflict: Bool = false,
        contextFacts: [UUID: PhotoSimilarityFacts]? = nil, bracketIndex: RepeatedFixBracketIndex? = nil) throws -> PhotoMetadataSuggestion {
        let references = references.sorted { $0.photoID.uuidString < $1.photoID.uuidString }
        guard references.count <= 8, !references.contains(where: { $0.photoID == target.photoID }),
              Set(references.map(\.photoID)).count == references.count,
              memberPhotoIDs.contains(target.photoID), references.allSatisfy({ memberPhotoIDs.contains($0.photoID) }) else { throw AIPhotoError.invalidContext }
        let coordinates = references.compactMap(\.coordinate)
        let center = coordinates.first
        let coherent = center.map { center in coordinates.allSatisfy { GeoMath.distance(center, $0) <= 250 } } ?? false
        var repeatedReferenceRun: PhotoMetadataSuggestion.RepeatedFix?
        var originalGPSContext: [PhotoMetadataSuggestion.Reference]?
        if coherent, !movingConflict, similarityResultID == nil, references.count >= 2,
           let center, let current = target.coordinate, target.locationBasis == .embedded,
           GeoMath.distance(current, center) > 500,
           let model = target.camera?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty,
           references.allSatisfy({ ref in
               guard let name = ref.camera?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
               return ref.locationBasis == .embedded && !name.isEmpty && name != model
           }) {
            // A write re-reads the trip's photos in its own transaction. This also
            // rejects an older pin suggestion when a clock edit introduces counterevidence.
            let all = try contextFacts ?? readPhotoSimilarityFacts(ids: memberPhotoIDs)
            if coordinates.allSatisfy({ $0 == center }) {
                if let bracketIndex {
                    repeatedReferenceRun = bracketIndex.sharedRun(for: references)
                } else {
                    let eligible = Set(all.values.filter(RepeatedCameraFixIndex.hasOriginalFix).map(\.photoID))
                    let runs = try RepeatedCameraFixIndex.build(facts: all, eligible: eligible, requested: Set(references.map(\.photoID)))
                    repeatedReferenceRun = RepeatedFixBracketIndex.sharedRun(for: references, in: runs)
                }
            }
            let context = CameraModelGPSComparison.compare(target: target.photoID, moments: workspace.photos) { all[$0]?.metadata }
            if let context, context.bracketsAgree {
                originalGPSContext = context.samples.compactMap { all[$0.id]?.originalGPSReference }
            }
        }
        return try Self.assembledMetadataSuggestion(workspace: workspace, target: target, references: references,
            similarityResultID: similarityResultID, movingConflict: movingConflict, coherent: coherent, center: center,
            coordinates: coordinates, repeatedReferenceRun: repeatedReferenceRun, originalGPSContext: originalGPSContext)
    }

    /// `makeMetadataSuggestion` of a photo without references: the same check and the same suggestion, from
    /// the given values alone (no references, so nothing is read from the library or the session).
    private nonisolated static func referencelessMetadataSuggestion(workspace: TripWorkspace, memberPhotoIDs: Set<UUID>,
        target: PhotoSimilarityFacts) throws -> PhotoMetadataSuggestion {
        guard memberPhotoIDs.contains(target.photoID) else { throw AIPhotoError.invalidContext }
        return try assembledMetadataSuggestion(workspace: workspace, target: target, references: [], similarityResultID: nil,
            movingConflict: false, coherent: false, center: nil, coordinates: [], repeatedReferenceRun: nil, originalGPSContext: nil)
    }

    /// The suggestion made from what `makeMetadataSuggestion` checked and read; uses only the given values.
    private nonisolated static func assembledMetadataSuggestion(workspace: TripWorkspace, target: PhotoSimilarityFacts,
        references: [PhotoSimilarityFacts], similarityResultID: UUID?, movingConflict: Bool, coherent: Bool, center: GeoCoordinate?,
        coordinates: [GeoCoordinate], repeatedReferenceRun: PhotoMetadataSuggestion.RepeatedFix?,
        originalGPSContext: [PhotoMetadataSuggestion.Reference]?) throws -> PhotoMetadataSuggestion {
        let proposed = coherent && !movingConflict && originalGPSContext == nil && repeatedReferenceRun == nil ? center : nil
        let radius = proposed.map { center in max(250, coordinates.map { GeoMath.distance(center, $0) }.max() ?? 0) }
        let issue: PhotoMetadataSuggestion.Issue = target.time == nil
            ? (target.coordinate == nil ? .missingTimeAndLocation : .missingTime)
            : target.coordinate == nil ? .missingLocation : .suspectLocation
        let times = references.compactMap(\.time)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let source = MetadataProposalIdentity(tripRevisionID: workspace.revision.id, target: target.metadataReference,
            references: references.map(\.metadataReference), similarityResultID: similarityResultID, method: movingConflict ? PhotoMetadataSuggestion.movingGPSMethod : repeatedReferenceRun != nil ? "repeated-reference-gps-v1" : originalGPSContext != nil ? "conflicting-camera-locations-v1" : "photo-metadata-review-v1", originalGPSContext: originalGPSContext, repeatedReferenceRun: repeatedReferenceRun)
        return .init(id: FileDigest.sha256(try encoder.encode(source)), tripID: workspace.revision.trip.id,
            tripRevisionID: workspace.revision.id, target: source.target, references: source.references, issue: issue,
            proposedCoordinate: proposed, radiusMeters: radius, earliestReferenceTime: times.min(), latestReferenceTime: times.max(),
            similarityResultID: similarityResultID, reasons: repeatedReferenceRun.map { run in [
                "기준 카메라의 사진 \(run.count)장에 같은 GPS 값이 이어집니다. 같은 곳에 머문 것인지 이전 위치가 반복된 것인지 구분할 수 없습니다.",
                "이 기록만으로 다른 카메라의 촬영 위치를 옮길 수 없습니다. 사진을 비교하고 직접 확인한 위치가 있으면 선택하세요."
            ] } ?? (originalGPSContext != nil ? [
                "다른 모델의 기준 사진과 이 모델의 앞뒤 사진에 서로 다른 위치가 기록돼 있습니다. 같은 카메라에 이전 GPS가 남았을 수도 있습니다.",
                "어느 위치가 맞는지 단정할 수 없어 보정 핀을 제안하지 않습니다. 사진을 비교하거나 직접 확인한 위치를 선택하세요."
            ] : movingConflict ? [
                "다른 카메라 모델로 찍은 앞뒤 사진은 가까운 거리에서 이동했지만 이 사진의 GPS만 1km 이상 떨어져 있습니다.",
                "같은 일행인지, 카메라 시각이 맞는지 사진을 비교하세요. 이동 중 촬영 위치를 특정할 수 없어 보정 핀은 제안하지 않습니다."
            ] : [
                references.isEmpty ? "비교할 시각·위치 근거가 부족합니다. 관련 사진을 직접 고르거나 비슷한 사진을 비교하세요."
                    : similarityResultID == nil ? "15분 안의 앞뒤 사진 위치가150m 이내에 모입니다. 같은 장소라는 증명은 아니므로 사진 내용을 비교하세요."
                    : "사용자가 고른 시각적으로 비슷한 사진의 정보입니다. 시각 유사도는 같은 장소·시간의 증명이 아닙니다.",
                coherent ? "기준 사진 주변250m 이상 범위의 장소 연결 제안입니다. 정확한 촬영 GPS가 아닙니다." : "기준 위치가 없거나 서로 떨어져 있어 위치를 제안하지 않습니다.",
                "기준 사진의 시각 범위만 제시합니다. 실제 촬영 시각은 사용자가 확인해 직접 지정해야 합니다."
            ]), method: source.method, originalGPSContext: originalGPSContext, repeatedReferenceRun: repeatedReferenceRun)
    }
}

private struct MetadataProposalIdentity: Encodable {
    let tripRevisionID: UUID
    let target: PhotoMetadataSuggestion.Reference
    let references: [PhotoMetadataSuggestion.Reference]
    let similarityResultID: UUID?
    let method: String
    let originalGPSContext: [PhotoMetadataSuggestion.Reference]?
    let repeatedReferenceRun: PhotoMetadataSuggestion.RepeatedFix?
}

private extension LibrarySession.PhotoSimilarityFacts {
    // The context compares embedded positions, even when a neighbor has an
    // edited location. Its corrected clock still determines chronological order.
    var originalGPSReference: PhotoMetadataSuggestion.Reference? {
        guard let lat = metadata.latitude, let lon = metadata.longitude,
              let gps = try? GeoCoordinate(latitude: lat, longitude: lon) else { return nil }
        return .init(photoID: photoID, recordSHA256: recordSHA256, clockRevisionID: clockRevisionID,
            locationRevisionID: nil, time: time, coordinate: gps, placeName: nil)
    }

}

extension LibrarySession.PhotoSimilarityFacts {
    var metadataReference: PhotoMetadataSuggestion.Reference {
        .init(photoID: photoID, recordSHA256: recordSHA256, clockRevisionID: clockRevisionID,
            locationRevisionID: locationRevisionID, time: time, coordinate: coordinate, placeName: placeName)
    }
}
