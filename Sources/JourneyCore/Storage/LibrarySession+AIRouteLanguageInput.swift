import Foundation

extension LibrarySession {
    public func prepareAIRouteLanguageInput(tripID: UUID, movementID: UUID, instruction: String,
        currentStages: [RecallRouteStageBoundary], displayTimeZoneID: String = "UTC") throws -> AIRouteLanguageInput {
        try database.execute("BEGIN DEFERRED")
        do {
            let value = try readAIRouteLanguageInput(tripID: tripID, movementID: movementID, instruction: instruction, currentStages: currentStages,
                displayTimeZoneID: displayTimeZoneID)
            try database.execute("COMMIT"); return value
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    func readAIRouteLanguageInput(tripID: UUID, movementID: UUID, instruction: String,
        currentStages: [RecallRouteStageBoundary], displayTimeZoneID: String) throws -> AIRouteLanguageInput {
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, instruction.count <= 2000, instruction.utf8.count <= 8000,
              let zone = TimeZone(identifier: displayTimeZoneID) else {
            throw AIJournalError.invalidScope(String(localized: "이동 설명은2,000자 이내로 입력하세요."))
        }
        let workspace = try tripWorkspace(tripID: tripID)
        guard !workspace.isHistorical, !workspace.isAnalysisStale, let analysis = workspace.analysis,
              let movement = analysis.movements.first(where: { $0.id == movementID }) else { throw AIJournalError.staleInput }
        let byID = Dictionary(uniqueKeysWithValues: workspace.observations.map { ($0.id, $0) })
        let base = movement.pointIDs.compactMap { byID[$0] }
        guard base.count == movement.pointIDs.count else { throw AIJournalError.staleInput }
        let selection = try PhotoTrackRouteConstraints(observations: workspace.observations).select(photoPoints: base)
        if let reason = selection.unknownReason { throw AIJournalError.invalidScope(reason) }
        let input = try RecallRouteStageInput(points: selection.points.sorted { $0.timestamp < $1.timestamp })
        _ = try input.makeStages(boundaries: currentStages)
        var verified = Set<UUID>()
        try verifyRoutingTrackSupport(input.points.filter { $0.origin.isTrackEvidence } + selection.supportingTrackPoints, verified: &verified)
        let provenance = try journalObservationProvenance(input.points + selection.supportingTrackPoints)
        let indices = Dictionary(uniqueKeysWithValues: input.points.enumerated().map { ($0.element.id, $0.offset) })
        var chosen = Set([0, input.points.count - 1] + currentStages.compactMap { indices[$0.endObservationID] })
        for (index, point) in input.points.enumerated() where chosen.count < 64 && point.origin.isPhotoEvidence { chosen.insert(index) }
        for step in 0..<64 where chosen.count < 64 { chosen.insert(step * (input.points.count - 1) / 63) }
        let formatter = ZoneFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd HH:mm:ss XXX"
        let choices = chosen.sorted().map { index -> AIRouteLanguageContext.Point in
            let point = input.points[index]
            let label = workspace.photos.first { photo in
                photo.time == point.timestamp && photo.manualAnchor != nil && photo.coordinate.map { GeoMath.distance($0, point.coordinate) <= 1 } == true
            }?.manualAnchor?.placeName.nonEmptyName
            return .init(id: point.id, index: index, time: point.timestamp, coordinate: point.coordinate, label: label,
                localTime: formatter.string(from: point.timestamp))
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try AIRouteLanguageInput(context: .init(version: "recall-route-language-input-v1", tripID: tripID,
            tripRevisionID: workspace.revision.id, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
            movementID: movementID, fullInputDigest: FileDigest.sha256(encoder.encode(input.points)), originalPointCount: input.points.count,
            points: choices, currentStages: currentStages, instruction: instruction, sourceDigests: provenance.digests, timeZoneID: displayTimeZoneID,
            partitionRevisionID: try activeRecallRoutePartitions(workspace: workspace).first(where: { $0.movementID == movementID })?.id))
    }
    func assertCurrentAIRouteLanguageInput(_ input: AIRouteLanguageInput) throws {
        let context = input.context
        let fresh = try readAIRouteLanguageInput(tripID: context.tripID, movementID: context.movementID,
            instruction: context.instruction, currentStages: context.currentStages, displayTimeZoneID: context.timeZoneID)
        guard fresh.fingerprint == input.fingerprint else { throw AIJournalError.staleInput }
    }
}
