import Foundation

extension LibrarySession {
    public func flightPhotoForecastHistory(tripID: UUID) throws -> [FlightPhotoForecastRevision] {
        try database.entities("flightPhotoForecast", as: FlightPhotoForecastRevision.self).filter { $0.tripID == tripID }
    }
    public func prepareFlightPhotoForecasts(proposalID: UUID) throws -> FlightPhotoForecastDraft {
        try database.execute("BEGIN DEFERRED")
        do {
            let result = try readFlightPhotoForecastDraft(proposalID: proposalID)
            try Task.checkCancellation(); try database.execute("COMMIT"); return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    private func readFlightPhotoForecastDraft(proposalID: UUID) throws -> FlightPhotoForecastDraft {
        let flights = try flightRouteSnapshot()
        guard let proposal = flights.proposals.first(where: { $0.id == proposalID }), proposal.geometry.kind == .greatCircleFallback,
              proposal.fitsEvidenceBounds,
              let evidence = flights.evidence.first(where: { $0.id == proposal.evidenceID }) else {
            throw LibraryError.temporal(String(localized: "현재 여행의 공항·시각 기반 가설을 계산한 뒤 사진의 대략적인 예상 위치를 볼 수 있습니다. 경로선 승인은 필요하지 않습니다."))
        }
        try validateFlightProposal(proposal)
        let review = flights.review(for: proposal.id)
        let workspace = try tripWorkspace(tripID: proposal.tripID)
        let photos = Dictionary(uniqueKeysWithValues: try database.photos().map { ($0.id, $0) })
        var candidates: [FlightPhotoForecastCandidate] = [], unknown: [UUID] = [], existing = 0
        for moment in workspace.photos {
            try Task.checkCancellation()
            guard let time = moment.time else { unknown.append(moment.id); continue }
            guard time >= evidence.annotation.departure, time <= evidence.annotation.arrival else { continue }
            guard moment.coordinate == nil, moment.manualAnchor == nil else { existing += 1; continue }
            guard let photo = photos[moment.id], let forecast = try endpointForecast(at: time, proposal: proposal, evidence: evidence) else { continue }
            candidates.append(.init(photoID: moment.id, filename: photo.filename, correctedTime: time,
                clockRevisionID: moment.clockRevisionID, metadataSignature: try flightPhotoMetadataSignature(photo), forecast: forecast))
        }
        candidates.sort { $0.correctedTime == $1.correctedTime ? $0.id.uuidString < $1.id.uuidString : $0.correctedTime < $1.correctedTime }
        let latest = try latestFlightPhotoForecasts(tripID: proposal.tripID)
        return .init(id: UUID(), tripID: proposal.tripID, tripRevisionID: workspace.revision.id, flightProposalID: proposal.id,
            flightReviewID: review?.id, flightEvidenceID: evidence.id, evidenceDigest: evidence.bundleDigest,
            flightLabel: evidence.annotation.label, departure: evidence.annotation.departure, arrival: evidence.annotation.arrival, from: evidence.annotation.from, to: evidence.annotation.to,
            candidates: candidates, unknownTimePhotoIDs: unknown.sorted { $0.uuidString < $1.uuidString }, existingLocationCount: existing,
            previousRevisionIDs: latest.mapValues(\.id))
    }
    @discardableResult public func saveFlightPhotoForecasts(_ draft: FlightPhotoForecastDraft, photoIDs: Set<UUID>, reason: String) throws -> [FlightPhotoForecastRevision] {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(photoIDs.count), !reason.isEmpty, reason.count <= 4000 else {
            throw LibraryError.temporal(String(localized: "예상 위치를 표시할 사진1~32장과 검토 이유를 정해주세요(4,000자 이내)."))
        }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let fresh = try readFlightPhotoForecastDraft(proposalID: draft.flightProposalID)
            guard fresh.tripID == draft.tripID, fresh.tripRevisionID == draft.tripRevisionID,
                  fresh.flightReviewID == draft.flightReviewID, fresh.flightEvidenceID == draft.flightEvidenceID,
                  fresh.evidenceDigest == draft.evidenceDigest else { throw staleFlightPhotoForecast() }
            let current = Dictionary(uniqueKeysWithValues: fresh.candidates.map { ($0.id, $0) })
            let chosen = draft.candidates.filter { photoIDs.contains($0.id) }
            guard chosen.count == photoIDs.count, chosen.allSatisfy({ current[$0.id] == $0 && fresh.previousRevisionIDs[$0.id] == draft.previousRevisionIDs[$0.id] }) else {
                throw staleFlightPhotoForecast()
            }
            var records: [FlightPhotoForecastRevision] = []
            for value in chosen {
                try Task.checkCancellation()
                let record = FlightPhotoForecastRevision(id: UUID(), tripID: fresh.tripID, tripRevisionID: fresh.tripRevisionID,
                    flightProposalID: fresh.flightProposalID, flightReviewID: fresh.flightReviewID, flightEvidenceID: fresh.flightEvidenceID,
                    evidenceDigest: fresh.evidenceDigest, photoID: value.id, correctedTime: value.correctedTime,
                    clockRevisionID: value.clockRevisionID, metadataSignature: value.metadataSignature, forecast: value.forecast,
                    enabled: true, reason: reason, createdAt: Date(), supersedesID: fresh.previousRevisionIDs[value.id])
                try database.insert(record, id: record.id, kind: "flightPhotoForecast"); records.append(record)
            }
            try Task.checkCancellation(); try database.execute("COMMIT"); return records
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    public func hideFlightPhotoForecasts(tripID: UUID, expectedRevisionIDs: [UUID:UUID], reason: String) throws {
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(expectedRevisionIDs.count), !reason.isEmpty, reason.count <= 4000 else { throw staleFlightPhotoForecast() }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let latest = try latestFlightPhotoForecasts(tripID: tripID)
            guard expectedRevisionIDs.allSatisfy({ latest[$0.key]?.id == $0.value }) else { throw staleFlightPhotoForecast() }
            for id in expectedRevisionIDs.keys {
                try Task.checkCancellation()
                guard let old = latest[id] else { throw staleFlightPhotoForecast() }
                let record = FlightPhotoForecastRevision(id: UUID(), tripID: old.tripID, tripRevisionID: old.tripRevisionID,
                    flightProposalID: old.flightProposalID, flightReviewID: old.flightReviewID, flightEvidenceID: old.flightEvidenceID,
                    evidenceDigest: old.evidenceDigest, photoID: old.photoID, correctedTime: old.correctedTime,
                    clockRevisionID: old.clockRevisionID, metadataSignature: old.metadataSignature, forecast: old.forecast,
                    enabled: false, reason: reason, createdAt: Date(), supersedesID: old.id)
                try database.insert(record, id: record.id, kind: "flightPhotoForecast")
            }
            try Task.checkCancellation(); try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    func currentFlightPhotoForecasts(workspace: TripWorkspace) throws -> (records: [FlightPhotoForecastRevision], hiddenCount: Int) {
        guard !workspace.isHistorical else { return ([], 0) }
        let latest = try latestFlightPhotoForecasts(tripID: workspace.revision.trip.id)
        if latest.isEmpty { return ([], 0) }
        let flights = try flightRouteSnapshot(), trip = workspace.revision.trip
        let moments = Dictionary(uniqueKeysWithValues: workspace.photos.map { ($0.id, $0) })
        let photos = Dictionary(uniqueKeysWithValues: try database.photos().map { ($0.id, $0) })
        var records: [FlightPhotoForecastRevision] = [], hidden = 0, verified = Set<UUID>(), invalid = Set<UUID>()
        for value in latest.values where value.enabled {
            try Task.checkCancellation()
            guard let moment = moments[value.photoID], moment.coordinate == nil, moment.manualAnchor == nil else { continue }
            guard let photo = photos[value.photoID], moment.time == value.correctedTime, moment.clockRevisionID == value.clockRevisionID,
                  try flightPhotoMetadataSignature(photo) == value.metadataSignature,
                  value.createdAt.timeIntervalSince1970.isFinite, !value.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.reason.count <= 4000,
                  let proposal = flights.proposals.first(where: { $0.id == value.flightProposalID && $0.tripID == trip.id && $0.geometry.kind == .greatCircleFallback }),
                  flights.review(for: proposal.id)?.id == value.flightReviewID,
                  let evidence = flights.evidence.first(where: { $0.id == value.flightEvidenceID && $0.tripID == trip.id }),
                  proposal.evidenceID == evidence.id, proposal.evidenceDigest == evidence.bundleDigest, evidence.bundleDigest == value.evidenceDigest,
                  evidence.annotation.departure >= trip.start, evidence.annotation.arrival <= trip.end else { hidden += 1; continue }
            if verified.insert(evidence.id).inserted {
                do { _ = try rawFlightEvidence(evidenceID: evidence.id) }
                catch is CancellationError { throw CancellationError() }
                catch { invalid.insert(evidence.id) }
            }
            guard !invalid.contains(evidence.id), try endpointForecast(at: value.correctedTime, proposal: proposal, evidence: evidence) == value.forecast else {
                hidden += 1; continue
            }
            records.append(value)
        }
        return (records.sorted { $0.correctedTime == $1.correctedTime ? $0.photoID.uuidString < $1.photoID.uuidString : $0.correctedTime < $1.correctedTime }, hidden)
    }
    private func latestFlightPhotoForecasts(tripID: UUID) throws -> [UUID: FlightPhotoForecastRevision] {
        let values = try flightPhotoForecastHistory(tripID: tripID)
        guard values.count <= 100_000 else { throw LibraryError.temporal(String(localized: "비행 사진 예상 기록이 너무 많습니다. 보관함 점검이 필요합니다.")) }
        return Dictionary(values.map { ($0.photoID, $0) }, uniquingKeysWith: { _, newer in newer })
    }
    private func flightPhotoMetadataSignature(_ photo: PhotoRecord) throws -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        // Digest of the retained archive record, not a claim about current original bytes.
        return FileDigest.sha256(try encoder.encode(photo))
    }
    private func endpointForecast(at time: Date, proposal: FlightRouteProposal, evidence: FlightEvidence) throws -> FlightPhotoEndpointForecast? {
        try FlightPhotoEndpointForecast.make(at: time, annotation: evidence.annotation, maximumSpeed: proposal.profile.maximumSpeedMetersPerSecond,
            endpointRadius: proposal.profile.endpointRadiusMeters, timeTolerance: proposal.profile.endpointTimeToleranceSeconds)
    }
    private func staleFlightPhotoForecast() -> LibraryError {
        .temporal(String(localized: "사진 시각·항공 검토·이전 예상 표시가 바뀌었습니다. 최신 제안을 다시 확인하세요."))
    }
}
