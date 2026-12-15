import Foundation
import AppKit
import JourneyCore

extension ArchiveStore {
    var flightEvidence: FlightEvidence? { flightState?.evidence.first { $0.id == flightEvidenceID } }
    var flightProposal: FlightRouteProposal? { flightState?.proposals.first { $0.id == flightProposalID } }
    var flightReview: FlightRouteReview? { flightProposalID.flatMap { flightState?.review(for: $0) } }
    var flightPoints: [TrackObservation] {
        guard let evidence = flightEvidence else { return [] }
        return flightWorkspace?.observations.filter { $0.origin.isTrackEvidence && $0.timestamp >= evidence.annotation.departure && $0.timestamp <= evidence.annotation.arrival } ?? []
    }
    var flightIsStale: Bool { flightWorkspace?.isAnalysisStale != false || flightProposal.map { $0.analysisID != flightWorkspace?.analysis?.id } == true }
    var canCalculateFlight: Bool {
        flightEvidence != nil && flightWorkspace?.analysis != nil && flightWorkspace?.isAnalysisStale == false &&
        (flightKind == FlightGeometry.Kind.greatCircleFallback.rawValue || (2...100000).contains(flightIncludedIDs.count)) &&
        (1...86400).contains(flightGap) && flightSpeed > 0 && flightSpeed <= 1000 &&
        (0...10000).contains(flightAccuracy) && (0...100000).contains(flightRadius) && (0...3600).contains(flightTolerance)
    }
    func resetFlight() {
        flightState = nil; flightTripID = nil; flightWorkspace = nil; flightEvidenceID = nil
        flightCandidateContext = nil
        flightIncludedIDs = []; flightImportDraft = nil; clearFlightResult()
    }
    func clearFlightResult() { flightProposalID = nil; flightPointID = nil; flightReason = "" }
    func loadFlight(resetSelection: Bool = false) {
        guard let session else { return }
        perform {
            self.activity = String(localized: "보관한 항공 자료 읽는 중…")
            self.flightState = try await session.flightRouteSnapshot()
            if self.flightTripID == nil { self.flightTripID = self.trips.first?.trip.id }
            let previous = self.flightWorkspace
            let previousEvidenceID = self.flightEvidenceID
            if let trip = self.flightTripID { self.flightWorkspace = try await session.tripWorkspace(tripID: trip) }
            if self.flightEvidence?.tripID != self.flightTripID || self.flightEvidenceID == nil {
                if let context = self.flightCandidateContext, let trip = self.flightTripID {
                    let matches = context.matchingEvidence(in: self.flightState?.evidence ?? [], tripID: trip)
                    self.flightEvidenceID = matches.count == 1 ? matches.first?.id : nil
                } else {
                    self.flightEvidenceID = self.flightState?.evidence.first { $0.tripID == self.flightTripID }?.id
                }
            }
            if resetSelection || previousEvidenceID != self.flightEvidenceID ||
                previous?.analysis?.id != self.flightWorkspace?.analysis?.id || previous == nil { self.selectFlightEvidence() }
            if let candidate = self.flightCandidateContext, let trip = self.flightTripID,
               let evidenceID = self.flightEvidenceID, self.flightProposalID == nil,
               candidate.matchingEvidence(in: self.flightState?.evidence ?? [], tripID: trip).map(\.id) == [evidenceID] {
                let selected = try await session.preferredReviewedFlightProposal(tripID: trip, evidenceID: evidenceID)
                guard self.session === session, self.flightTripID == trip, self.flightEvidenceID == evidenceID,
                      self.flightCandidateContext?.id == candidate.id, self.flightProposalID == nil else { return }
                self.flightProposalID = selected?.id
            }
        }
    }
    func openFlightReview(candidate: RecallAirLegCandidate?, tripID: UUID?) {
        flightCandidateContext = candidate
        flightTripID = tripID
        if candidate != nil {
            flightEvidenceID = nil
            clearFlightResult()
        }
        routeReviewSource = "flight"
        navigation = "routes"
    }
    func selectFlightEvidence() { clearFlightResult(); flightIncludedIDs = Set(flightPoints.map(\.id)) }
    func chooseFlightEvidence(_ id: UUID?) {
        flightEvidenceID = id
        selectFlightEvidence()
    }
    func chooseFlightPoints(_ ids: Set<UUID>) {
        guard flightIncludedIDs != ids else { return }
        flightIncludedIDs = ids
        clearFlightResult()
    }
    func prepareFlightImport() {
        guard !isBusy, let session, let trip = flightWorkspace?.revision.trip else { return }
        let panel = NSOpenPanel(); panel.title = String(localized: "항공 자료 가져오기")
        panel.message = String(localized: "내 기기의 항공권·문서(16MiB 이하)를 고르세요. 원문을 보관하며 시각과 출발·도착 좌표는 직접 입력합니다. 이 과정에서 OCR이나 업로드를 하지 않습니다.")
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        Task {
            guard let file = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            flightImportDraft = FlightImportDraft(file: file, tripID: trip.id, start: trip.start, end: trip.end)
        }
    }
    func importFlight(_ draft: FlightImportDraft, annotation: FlightEvidenceAnnotation) {
        guard let session else { return }
        flightImportDraft = nil
        perform {
            self.activity = String(localized: "항공 문서와 직접 입력한 정보 보관 중…")
            let source = try await session.importFlightEvidence(at: draft.file, tripID: draft.tripID, annotation: annotation)
            self.flightState = try await session.flightRouteSnapshot(); self.flightEvidenceID = source.id
            self.selectFlightEvidence(); self.status = String(localized: "항공 문서 보관 완료 · 직접 입력한 정보로 유지")
        }
    }
    func calculateFlight() {
        guard let session, let trip = flightTripID, let evidence = flightEvidenceID, let kind = FlightGeometry.Kind(rawValue: flightKind) else { return }
        perform(cancellable: true) {
            self.activity = String(localized: "항공 경로와 근거 조건 확인 중…")
            let result = try await session.proposeFlightRoute(tripID: trip, evidenceID: evidence, kind: kind,
                includedObservationIDs: kind == .recordedTrackSamples ? Array(self.flightIncludedIDs) : nil,
                maximumGap: self.flightGap, maximumSpeed: self.flightSpeed, maximumAccuracy: self.flightAccuracy, endpointRadius: self.flightRadius, timeTolerance: self.flightTolerance)
            self.flightState = try await session.flightRouteSnapshot(); self.flightProposalID = result.id; self.flightReason = ""
            self.status = result.fitsEvidenceBounds ? String(localized: "항공 검토 결과 저장 완료 · 연결은 추정으로 유지") : String(localized: "항공 경로 미확인 또는 입력 조건 불일치")
        }
    }
    func reviewFlight(keep: Bool) {
        guard let session, let id = flightProposalID else { return }
        perform {
            _ = try await session.reviewFlightRoute(proposalID: id, keep: keep, reason: self.flightReason)
            self.flightState = try await session.flightRouteSnapshot(); self.flightReason = ""
            self.status = keep ? String(localized: "항공 연결을 추정으로 저장 · 실제 탑승 미확인") : String(localized: "항공 결과를 알 수 없음으로 변경 · 이전 기록 유지")
        }
    }
    func restoreFlightReview(_ review: FlightRouteReview) {
        guard let session else { return }
        perform {
            _ = try await session.reviewFlightRoute(proposalID: review.proposalID, keep: review.keep, reason: "Restored review \(review.id.uuidString): " + String(review.reason.prefix(3900)))
            self.flightState = try await session.flightRouteSnapshot(); self.flightReason = ""
            self.status = String(localized: "항공 검토를 새 기록으로 복원")
        }
    }
    func exportFlightGeometry() {
        guard let session, let id = flightProposalID, !isBusy else { return }
        let panel = NSOpenPanel(); panel.title = String(localized: "검토한 항공 경로 내보내기")
        panel.message = String(localized: "구간별 경로와 미확인 공백을 구분해 저장합니다. 자료 출처, 분석 조건과 검토 근거를 포함합니다.")
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        Task {
            guard let folder = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform { let output = try await session.exportReviewedFlightRoute(proposalID: id, to: folder); self.status = String(localized: "항공 GeoJSON을 내보냈습니다: \(String(describing: output.lastPathComponent))") }
        }
    }
    func exportFlightDocument(_ id: UUID) {
        guard let session, !isBusy else { return }
        let panel = NSOpenPanel(); panel.title = String(localized: "보관한 항공 원본 문서 저장")
        panel.message = String(localized: "해시를 확인한 원문을 새 파일로 저장합니다. 기존 파일은 덮어쓰지 않습니다.")
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        Task {
            guard let folder = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform { let output = try await session.exportFlightEvidence(evidenceID: id, to: folder); self.status = String(localized: "보관한 원본 문서를 저장했습니다: \(String(describing: output.lastPathComponent))") }
        }
    }
}
