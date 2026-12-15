import Foundation
import CryptoKit

private struct FlightEvidenceBundle: Codable {
    let version: Int
    let tripID: UUID
    let annotation: FlightEvidenceAnnotation
    let filename: String
    let bytes: Data
    var basis: FlightEvidence.Basis? = nil
    var photoClue: FlightPhotoClue? = nil
}
extension LibrarySession {
    public func flightRouteSnapshot() throws -> FlightRouteSnapshot {
        try FlightRouteSnapshot(evidence: database.entities("flightEvidence", as: FlightEvidence.self), proposals: database.entities("flightProposal", as: FlightRouteProposal.self), reviews: database.entities("flightReview", as: FlightRouteReview.self))
    }
    /// Explicit local document retention. Document bytes are preserved; annotations are manually entered, never auto-extracted or verified.
    @discardableResult public func importFlightEvidence(at file: URL, tripID: UUID, annotation: FlightEvidenceAnnotation) throws -> FlightEvidence {
        _ = try tripWorkspace(tripID: tripID)
        guard annotation.departure.timeIntervalSince1970.isFinite, annotation.arrival.timeIntervalSince1970.isFinite,
              annotation.arrival > annotation.departure, annotation.arrival.timeIntervalSince(annotation.departure) <= 7 * 86400,
              !annotation.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, annotation.label.count <= 200,
              !annotation.attribution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, annotation.attribution.count <= 2000 else {
            throw LibraryError.temporal(String(localized: "항공편이나 문서의 이름, 출처, 출발·도착 시각을 입력하세요. 도착은 출발 이후 7일 이내여야 합니다."))
        }
        _ = try GeoCoordinate(latitude: annotation.from.latitude, longitude: annotation.from.longitude)
        _ = try GeoCoordinate(latitude: annotation.to.latitude, longitude: annotation.to.longitude)
        let access = ScopedAccess(file); defer { withExtendedLifetime(access) {} }
        let before = try FileFingerprint.read(file)
        guard before.bytes > 0, before.bytes <= 16 * 1024 * 1024 else { throw LibraryError.temporal(String(localized: "이 Mac에서 16MiB 이하의 항공권이나 여행 문서를 선택하세요.")) }
        let raw = try Data(contentsOf: file)
        guard try FileFingerprint.read(file) == before else { throw LibraryError.temporal(String(localized: "읽는 도중 문서가 변경됐습니다. 파일 내보내기가 끝나면 다시 시도하세요.")) }
        let bundle = FlightEvidenceBundle(version: 1, tripID: tripID, annotation: annotation, filename: file.lastPathComponent, bytes: raw)
        return try retainFlightEvidence(bundle)
    }

    /// A personally confirmed statement is retained as such. No placeholder
    /// ticket file, machine-created document or observed flight trace is implied.
    @discardableResult public func recordFlightStatement(tripID: UUID, expectedTripRevisionID: UUID,
        annotation: FlightEvidenceAnnotation, statement: String, photoClue: FlightPhotoClue? = nil) throws -> FlightEvidence {
        let workspace = try tripWorkspace(tripID: tripID)
        let statement = statement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !workspace.isHistorical, workspace.revision.id == expectedTripRevisionID,
              !statement.isEmpty, statement.count <= 8000, statement.utf8.count <= 32_000,
              annotation.departure.timeIntervalSince1970.isFinite, annotation.arrival.timeIntervalSince1970.isFinite,
              annotation.departure >= workspace.revision.trip.start, annotation.arrival <= workspace.revision.trip.end,
              annotation.arrival > annotation.departure, annotation.arrival.timeIntervalSince(annotation.departure) <= 7 * 86400,
              !annotation.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, annotation.label.count <= 200, annotation.label.utf8.count <= 800,
              !annotation.attribution.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, annotation.attribution.count <= 2000, annotation.attribution.utf8.count <= 8000 else {
            throw LibraryError.temporal(String(localized: "현재 여행 안의 출발·도착 시각과 공항, 직접 확인한 기록을 입력하세요. 촬영 시각을 이착륙 시각으로 자동 대입하지 않습니다."))
        }
        _ = try GeoCoordinate(latitude: annotation.from.latitude, longitude: annotation.from.longitude)
        _ = try GeoCoordinate(latitude: annotation.to.latitude, longitude: annotation.to.longitude)
        let bundle = FlightEvidenceBundle(version: photoClue == nil ? 2 : 3, tripID: tripID, annotation: annotation,
            filename: "Human-Flight-Statement.txt", bytes: Data(statement.utf8), basis: .humanStatement, photoClue: photoClue)
        return try retainFlightEvidence(bundle, expectedTripRevisionID: expectedTripRevisionID)
    }

    private func retainFlightEvidence(_ bundle: FlightEvidenceBundle, expectedTripRevisionID: UUID? = nil) throws -> FlightEvidence {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(bundle), digest = flightDigest(bytes)
        let evidence = FlightEvidence(id: UUID(), tripID: bundle.tripID, filename: bundle.filename,
            sourceDigest: flightDigest(bundle.bytes), bundleDigest: digest, annotation: bundle.annotation, createdAt: Date(),
            basis: bundle.basis, photoClue: bundle.photoClue)
        try database.execute("BEGIN IMMEDIATE")
        do {
            if let expectedTripRevisionID {
                let workspace = try tripWorkspace(tripID: bundle.tripID)
                guard workspace.revision.id == expectedTripRevisionID else {
                    throw LibraryError.temporal(String(localized: "여행 정보가 바뀌었습니다. 출도착 기록을 다시 확인하세요."))
                }
                if let clue = bundle.photoClue {
                    // A ticket photo can predate the trip without being part of
                    // its chronology. It must still be explicitly linked to it.
                    guard workspace.revision.trip.photoIDs.contains(clue.photoID) else { throw NativeOCRError.invalidInput }
                    _ = try flightPhotoClueText(clue)
                }
            }
            if let existing = try flightRouteSnapshot().evidence.first(where: { $0.bundleDigest == digest }) {
                _ = try rawFlightEvidence(evidenceID: existing.id)
                try database.execute("COMMIT"); return existing
            }
            try database.insert(evidence, id: evidence.id, kind: "flightEvidence")
            try database.execute("INSERT INTO evidence_raw(source_id,sha256,bytes) VALUES(?,?,?)", [.text(evidence.id.uuidString), .text(digest), .data(bytes)])
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
        return evidence
    }
    public func rawFlightEvidence(evidenceID: UUID) throws -> Data {
        guard let evidence = try flightRouteSnapshot().evidence.first(where: { $0.id == evidenceID }),
              let bytes = try database.rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(evidenceID.uuidString)]).first,
              flightDigest(bytes) == evidence.bundleDigest else { throw LibraryError.temporal(String(localized: "보관한 항공 자료가 없거나 원본의 확인값(SHA-256)과 일치하지 않습니다.")) }
        let bundle = try JSONDecoder().decode(FlightEvidenceBundle.self, from: bytes)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let validBasis = (bundle.version == 1 && bundle.basis == nil && evidence.basis == nil && bundle.photoClue == nil) ||
            (((bundle.version == 2 && bundle.photoClue == nil) || (bundle.version == 3 && bundle.photoClue != nil)) &&
             bundle.basis == .humanStatement && evidence.basis == .humanStatement &&
             bundle.filename == "Human-Flight-Statement.txt" && bundle.bytes.count <= 32_000 &&
             String(data: bundle.bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
        guard validBasis, bundle.photoClue == evidence.photoClue, bundle.tripID == evidence.tripID, bundle.filename == evidence.filename,
              try encoder.encode(bundle.annotation) == encoder.encode(evidence.annotation), flightDigest(bundle.bytes) == evidence.sourceDigest else {
            throw LibraryError.temporal(String(localized: "항공 문서의 기록과 보관한 원자료가 일치하지 않습니다."))
        }
        return bundle.bytes
    }
    public func flightPhotoClueText(_ clue: FlightPhotoClue) throws -> String {
        let state = try readNativeOCRSnapshot()
        guard let result = state.results.first(where: { $0.id == clue.resultID }),
              let job = state.jobs.first(where: { $0.id == result.jobID && $0.scope.photoID == clue.photoID }),
              job.scope.sourceResultID == nil, state.state(for: job.id) == .completed else { throw NativeOCRError.invalidInput }
        let verified = try validatedNativeOCRResult(jobID: job.id)
        guard verified.id == clue.resultID,
              let line = verified.reading.observations.first(where: { $0.order == clue.observationOrder }) else { throw NativeOCRError.invalidInput }
        return line.text
    }
    public func exportFlightEvidence(evidenceID: UUID, to folder: URL) throws -> URL {
        let data = try rawFlightEvidence(evidenceID: evidenceID)
        guard let source = try flightRouteSnapshot().evidence.first(where: { $0.id == evidenceID }) else { throw LibraryError.temporal(String(localized: "보관한 항공 문서를 열 수 없습니다.")) }
        let access = ScopedAccess(folder); defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let output = try SafePath.resolve("FlightEvidence-\(source.id.uuidString)-\(source.filename)", under: folder)
        try ExclusiveFileExport.write(data, to: output)
        return output
    }
    @discardableResult public func proposeFlightRoute(tripID: UUID, evidenceID: UUID, kind: FlightGeometry.Kind,
        includedObservationIDs: [UUID]? = nil, maximumGap: Double = 120, maximumSpeed: Double = 400, maximumAccuracy: Double = 200,
        endpointRadius: Double = 50_000, timeTolerance: Double = 900, persist: Bool = true) throws -> FlightRouteProposal {
        let workspace = try tripWorkspace(tripID: tripID)
        guard let analysis = workspace.analysis, !workspace.isAnalysisStale,
              let evidence = try flightRouteSnapshot().evidence.first(where: { $0.id == evidenceID && $0.tripID == tripID }),
              maximumGap.isFinite, (1...86400).contains(maximumGap), maximumSpeed.isFinite, maximumSpeed > 0, maximumSpeed <= 1000,
              maximumAccuracy.isFinite, (0...10000).contains(maximumAccuracy), endpointRadius.isFinite, (0...100000).contains(endpointRadius),
              timeTolerance.isFinite, (0...3600).contains(timeTolerance) else { throw LibraryError.temporal(String(localized: "현재 여행 분석과 이 여행의 항공 문서를 선택하고 비행 범위를 확인하세요.")) }
        _ = try rawFlightEvidence(evidenceID: evidenceID)
        let annotation = evidence.annotation
        let eligible = workspace.observations.filter { $0.origin.isTrackEvidence && $0.timestamp >= annotation.departure && $0.timestamp <= annotation.arrival }
        let requested = Set(includedObservationIDs ?? eligible.map(\.id))
        let points: [TrackObservation]
        let geometry: FlightGeometry
        var sources: [String: String] = [:]
        var fits = annotation.departure >= workspace.revision.trip.start && annotation.arrival <= workspace.revision.trip.end
        switch kind {
        case .greatCircleFallback:
            guard includedObservationIDs == nil || includedObservationIDs?.isEmpty == true else { throw LibraryError.temporal(String(localized: "출발·도착 지점만으로 경로를 추정할 때는 중간 위치 기록을 함께 선택할 수 없습니다.")) }
            points = []; geometry = try FlightGeometryBuilder.greatCircle(from: annotation.from, to: annotation.to)
        case .recordedTrackSamples:
            points = eligible.filter { requested.contains($0.id) }.sorted { $0.timestamp == $1.timestamp ? $0.id.uuidString < $1.id.uuidString : $0.timestamp < $1.timestamp }
            guard points.count == requested.count, (2...100000).contains(points.count), let first = points.first, let last = points.last else { throw LibraryError.temporal(String(localized: "신고한 비행 시간 안에 기기나 사용자가 기록한 위치를 2~100,000개 선택하세요.")) }
            geometry = try FlightGeometryBuilder.fromTrack(points, maximumGap: maximumGap, maximumSpeed: maximumSpeed, maximumAccuracy: maximumAccuracy)
            let temporal = try temporalSnapshot()
            for id in Set(points.map(\.sourceID)) {
                guard let source = temporal.sources.first(where: { $0.id == id }), try rawEvidence(sourceID: id) != nil else { throw LibraryError.temporal(String(localized: "항공 위치 기록의 원자료를 찾을 수 없습니다.")) }
                sources[id.uuidString] = source.contentDigest
            }
            let endpointQuality = [first, last].allSatisfy { $0.accuracyMeters.map { $0.isFinite && $0 >= 0 && $0 <= maximumAccuracy } ?? true }
            fits = fits && endpointQuality && first.timestamp.timeIntervalSince(annotation.departure) <= timeTolerance && annotation.arrival.timeIntervalSince(last.timestamp) <= timeTolerance &&
                GeoMath.distance(first.coordinate, annotation.from) + (first.accuracyMeters ?? 0) <= endpointRadius &&
                GeoMath.distance(last.coordinate, annotation.to) + (last.accuracyMeters ?? 0) <= endpointRadius
        }
        let minimumDuration = GeoMath.distance(annotation.from, annotation.to) / maximumSpeed
        fits = fits && annotation.arrival.timeIntervalSince(annotation.departure) >= minimumDuration && !geometry.segments.isEmpty
        struct Request: Encodable {
            let version = "flight-association-v1"
            let analysis: UUID; let evidence: String; let kind: FlightGeometry.Kind; let ids: [UUID]
            let gap: Double; let speed: Double; let accuracy: Double; let radius: Double; let tolerance: Double
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let signature = flightDigest(try encoder.encode(Request(analysis: analysis.id, evidence: evidence.bundleDigest, kind: kind, ids: points.map(\.id), gap: maximumGap, speed: maximumSpeed, accuracy: maximumAccuracy, radius: endpointRadius, tolerance: timeTolerance)))
        if let existing = try flightRouteSnapshot().proposals.last(where: { $0.requestSignature == signature }) { return existing }
        let proposal = FlightRouteProposal(id: UUID(), tripID: tripID, analysisID: analysis.id, analysisSignature: analysis.inputSignature,
            evidenceID: evidence.id, evidenceDigest: evidence.bundleDigest, geometry: geometry, observations: points, sourceDigests: sources,
            profile: FlightRouteProfile(maximumGapSeconds: maximumGap, maximumSpeedMetersPerSecond: maximumSpeed, maximumAccuracyMeters: maximumAccuracy, endpointRadiusMeters: endpointRadius, endpointTimeToleranceSeconds: timeTolerance), fitsEvidenceBounds: fits,
            assumptions: ["Minimum endpoint travel duration under the declared \(maximumSpeed) m/s upper speed bound: \(minimumDuration) s. This is a feasibility limit, not actual aircraft performance.",
                "Ticket/document fields were manually transcribed and are not proof of boarding or historical operation.",
                "Association with the declared flight remains inferred even when source sample coordinates are observed/reported.",
                evidence.sourceBasis == .humanStatement ? "사용자가 직접 작성한 항공 기록입니다. 항공권·공식 운항 자료·관측 항적이 아닙니다." : "직접 입력한 문서 정보이며 실제 탑승·운항을 확정하지 않습니다.",
                "Endpoint bounds: \(endpointRadius) m including supplied accuracy, \(timeTolerance) s; unknown accuracy remains unknown."] + geometry.notes,
            requestSignature: signature, createdAt: Date())
        if persist { try database.insert(proposal, id: proposal.id, kind: "flightProposal") }
        return proposal
    }
    @discardableResult public func reviewFlightRoute(proposalID: UUID, keep: Bool, reason: String) throws -> FlightRouteReview {
        let snapshot = try flightRouteSnapshot()
        guard let proposal = snapshot.proposals.first(where: { $0.id == proposalID }), !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, reason.count <= 4000 else { throw LibraryError.temporal(String(localized: "저장한 항공 경로 후보를 선택하고 판단 근거를 4,000자 이내로 적으세요.")) }
        try validateFlightProposal(proposal)
        guard !keep || proposal.fitsEvidenceBounds else { throw LibraryError.temporal(String(localized: "항공 경로를 알 수 없거나 출발·도착 지점 또는 여행 시간과 맞지 않습니다.")) }
        let review = FlightRouteReview(id: UUID(), proposalID: proposalID, keep: keep, reason: reason, createdAt: Date(), supersedesID: snapshot.review(for: proposalID)?.id)
        try database.insert(review, id: review.id, kind: "flightReview")
        return review
    }
    func validateFlightProposal(_ proposal: FlightRouteProposal) throws {
        let workspace = try tripWorkspace(tripID: proposal.tripID)
        guard !workspace.isAnalysisStale, workspace.analysis?.id == proposal.analysisID, workspace.analysis?.inputSignature == proposal.analysisSignature,
              let evidence = try flightRouteSnapshot().evidence.first(where: { $0.id == proposal.evidenceID }), evidence.bundleDigest == proposal.evidenceDigest else { throw LibraryError.temporal(String(localized: "이전 여행 자료로 만든 항공 제안입니다. 최신 사진·위치 기록으로 여행을 다시 분석하고 항공 경로를 새로 계산한 뒤 검토하세요.")) }
        _ = try rawFlightEvidence(evidenceID: proposal.evidenceID)
        for (id, digest) in proposal.sourceDigests {
            guard let sourceID = UUID(uuidString: id), let raw = try rawEvidence(sourceID: sourceID), flightDigest(raw) == digest else { throw LibraryError.temporal(String(localized: "항공 위치 기록의 원자료가 없거나 변경됐습니다.")) }
        }
    }

    /// Reopen only an unambiguous, kept result tied to the current raw evidence.
    /// A recorded-track result takes precedence over an endpoint-only estimate.
    public func preferredReviewedFlightProposal(tripID: UUID, evidenceID: UUID) throws -> FlightRouteProposal? {
        try database.execute("BEGIN DEFERRED")
        do {
            let state = try flightRouteSnapshot()
            let workspace = try tripWorkspace(tripID: tripID)
            let scoped = state.proposals.filter {
                $0.tripID == tripID && $0.evidenceID == evidenceID &&
                    $0.analysisID == workspace.analysis?.id && $0.fitsEvidenceBounds &&
                    !$0.geometry.segments.isEmpty && state.review(for: $0.id)?.keep == true
            }
            let tracks = scoped.filter { $0.geometry.kind == .recordedTrackSamples }
            let preferred = tracks.isEmpty ? scoped : tracks
            let result: FlightRouteProposal?
            if !workspace.isHistorical, !workspace.isAnalysisStale, preferred.count == 1, let candidate = preferred.first {
                try validateFlightProposal(candidate)
                result = candidate
            } else { result = nil }
            try Task.checkCancellation()
            try database.execute("COMMIT")
            return result
        } catch { try? database.execute("ROLLBACK"); throw error }
    }
    private func flightDigest(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
}

extension LibrarySession {
    public func exportReviewedFlightRoute(proposalID: UUID, to folder: URL) throws -> URL {
        let snapshot = try flightRouteSnapshot()
        guard let proposal = snapshot.proposals.first(where: { $0.id == proposalID }), let review = snapshot.review(for: proposalID), review.keep,
              proposal.fitsEvidenceBounds, !proposal.geometry.segments.isEmpty, let evidence = snapshot.evidence.first(where: { $0.id == proposal.evidenceID }) else {
            throw LibraryError.temporal(String(localized: "먼저 근거와 일치하는 항공 경로 후보를 검토해 보관하세요. 내보낼 때 경로의 근거도 표시합니다."))
        }
        try validateFlightProposal(proposal)
        let formatter = ISO8601DateFormatter()
        let common: [String: Any] = ["associationState": "inferred", "geometryKind": proposal.geometry.kind.rawValue,
            "proposalID": proposal.id.uuidString, "reviewID": review.id.uuidString, "reason": review.reason, "analysisID": proposal.analysisID.uuidString,
            "analysisInputSHA256": proposal.analysisSignature, "sourceSHA256": evidence.sourceDigest, "evidenceBundleSHA256": evidence.bundleDigest,
            "maximumGapSeconds": proposal.profile.maximumGapSeconds, "maximumSpeedMetersPerSecond": proposal.profile.maximumSpeedMetersPerSecond,
            "maximumAccuracyMeters": proposal.profile.maximumAccuracyMeters, "endpointRadiusMeters": proposal.profile.endpointRadiusMeters,
            "endpointTimeToleranceSeconds": proposal.profile.endpointTimeToleranceSeconds,
            "label": evidence.annotation.label, "annotationOrigin": evidence.sourceBasis == .humanStatement ? "humanStatement" : "userTranscription",
            "evidenceBasis": evidence.sourceBasis.rawValue, "attribution": evidence.annotation.attribution,
            "declaredDepartureUTC": formatter.string(from: evidence.annotation.departure), "declaredArrivalUTC": formatter.string(from: evidence.annotation.arrival),
            "assumptions": proposal.assumptions, "sampleSourceSHA256": proposal.sourceDigests,
            "geometryCaveat": "Sample lines do not verify between-sample positions or flight identity. Dateline boundary vertices are derived for export."]
        var features: [[String: Any]] = []
        for segment in proposal.geometry.segments {
            var properties = common
            properties["sampleCoordinateState"] = segment.state.rawValue
            properties["observationIDs"] = segment.observationIDs.map { $0.uuidString }
            features.append(["type": "Feature", "geometry": ["type": "MultiLineString", "coordinates": flightExportParts(segment.geometry)], "properties": properties])
        }
        for gap in proposal.geometry.gaps {
            var properties = common
            properties["evidenceState"] = "unknown"; properties["gapReason"] = gap.reason
            properties["fromObservationID"] = gap.fromObservationID.uuidString; properties["toObservationID"] = gap.toObservationID.uuidString
            properties["startUTC"] = formatter.string(from: gap.start); properties["endUTC"] = formatter.string(from: gap.end)
            features.append(["type": "Feature", "geometry": NSNull(), "properties": properties])
        }
        let data = try JSONSerialization.data(withJSONObject: ["type": "FeatureCollection", "features": features], options: [.prettyPrinted, .sortedKeys])
        let access = ScopedAccess(folder); defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let output = try SafePath.resolve("Flight-\(proposal.id.uuidString)-\(review.id.uuidString).geojson", under: folder)
        try ExclusiveFileExport.write(data, to: output)
        return output
    }
    /// Split antimeridian crossings so GeoJSON never implies a line around the opposite side of Earth.
    private func flightExportParts(_ points: [GeoCoordinate]) -> [[[Double]]] {
        guard let first = points.first else { return [] }
        var result: [[[Double]]] = [], part = [[first.longitude, first.latitude]]
        for (a, b) in zip(points, points.dropFirst()) {
            if abs(b.longitude - a.longitude) > 180 {
                let adjusted = b.longitude + (b.longitude > a.longitude ? -360 : 360)
                let boundary = adjusted > a.longitude ? 180.0 : -180.0
                let fraction = (boundary - a.longitude) / (adjusted - a.longitude)
                let latitude = a.latitude + (b.latitude - a.latitude) * fraction
                part.append([boundary, latitude]); result.append(part)
                part = [[-boundary, latitude]]
            }
            part.append([b.longitude, b.latitude])
        }
        if part.count >= 2 { result.append(part) }
        return result
    }
}
