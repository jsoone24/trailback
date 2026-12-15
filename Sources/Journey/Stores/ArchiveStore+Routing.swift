import SwiftUI
import AppKit
import UniformTypeIdentifiers
import JourneyCore

extension ArchiveStore {
    var routeMovements: [MovementCandidate] { routeWorkspace?.analysis?.movements ?? [] }
    var routePoints: [TrackObservation] {
        let ids = Set(routeMovements.first { $0.id == routeMovementID }?.pointIDs ?? [])
        return routeWorkspace?.observations.filter { ids.contains($0.id) } ?? []
    }
    var routeProposal: RoadRouteProposal? { routingState?.proposals.first { $0.id == routeProposalID } }
    var routeOption: RoadRouteOption? {
        guard let proposal = routeProposal, proposal.hasCurrentTiming else { return nil }
        return proposal.options.first { $0.id == routeOptionID }
    }
    var routeReview: RoadRouteReview? { routeProposalID.flatMap { routingState?.review(for: $0) } }
    var routeIsStale: Bool { routeWorkspace?.isAnalysisStale == true || (routeProposal.map { $0.analysisID != routeWorkspace?.analysis?.id } ?? false) }
    var routeDataset: NetworkDataset? { routingState?.datasets.first { $0.id == (routeProposal?.datasetID ?? routeDatasetID) } }
    func resetRouting() {
        routingState = nil; routeTripID = nil; routeWorkspace = nil; routeMovementID = nil; routeDatasetID = nil
        routeIncludedIDs = []; clearRouteResult(); networkImportDraft = nil
    }
    func clearRouteResult() { routeProposalID = nil; routeOptionID = nil; routePointID = nil; routeReason = "" }
    func routeMovementChanged() { routeIncludedIDs = Set(routePoints.map(\.id)); clearRouteResult() }
    func routeInputIDs(for proposal: RoadRouteProposal?) -> Set<UUID> {
        let available = Set(routePoints.map(\.id))
        guard let proposal, proposal.tripID == routeTripID, proposal.movementID == routeMovementID,
              proposal.analysisID == routeWorkspace?.analysis?.id else { return available }
        // A saved partial result must not silently reselect observations that were excluded.
        return available.intersection(proposal.points.map(\.id))
    }
    func loadRouting() {
        guard let session else { return }
        perform {
            self.activity = String(localized: "경로 자료 읽는 중…")
            self.routingState = try await session.routingSnapshot()
            if self.routeDatasetID == nil { self.routeDatasetID = self.routingState?.datasets.first?.id }
            if self.routeTripID == nil { self.routeTripID = self.trips.first?.trip.id }
            if let id = self.routeTripID { self.routeWorkspace = try await session.tripWorkspace(tripID: id) }
            if !self.routeMovements.contains(where: { $0.id == self.routeMovementID }) { self.routeMovementID = self.routeMovements.first?.id }
            self.routeIncludedIDs = self.routeInputIDs(for: self.routeProposal)
        }
    }
    func prepareSelectedNetworkCoverage() {
        guard let session, let id = routeDatasetID, !isBusy else { return }
        perform(cancellable: true) {
            self.activity = String(localized: "기존 도로망 범위 준비 중…")
            let prepared = try await session.prepareNetworkExtent(datasetID: id)
            self.routingState = try await session.routingSnapshot()
            self.status = prepared ? String(localized: "도로망 범위 준비 완료") : String(localized: "도로망 범위가 이미 준비되어 있습니다.")
        }
    }
    var pendingNetworkCoverageCount: Int {
        routingState?.datasets.filter(\.needsCoveragePreparation).count ?? 0
    }
    func prepareAllNetworkCoverage() {
        guard let session, !isBusy else { return }
        perform(cancellable: true) {
            self.activity = String(localized: "보관한 도로망 확인 중…")
            let pending = try await session.networkDatasets().filter(\.needsCoveragePreparation)
            guard !pending.isEmpty else {
                self.status = String(localized: "준비가 필요한 도로망이 없습니다.")
                return
            }
            var prepared = 0, failed = 0
            do {
                for (index, dataset) in pending.enumerated() {
                    try Task.checkCancellation()
                    self.activity = String(localized: "도로망 검토 준비 중 · \(String(describing: index + 1))/\(String(describing: pending.count))")
                    do {
                        if try await session.prepareNetworkExtent(datasetID: dataset.id) { prepared += 1 }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        failed += 1
                    }
                }
                try Task.checkCancellation()
            } catch {
                // A completed dataset is already committed independently.
                if let state = try? await session.routingSnapshot() { self.routingState = state }
                throw error
            }
            self.routingState = try await session.routingSnapshot()
            self.status = failed == 0 ? String(localized: "지도 \(String(describing: prepared))곳을 준비했습니다") :
                String(localized: "지도 \(String(describing: prepared))곳을 준비했습니다 · \(String(describing: failed))곳은 읽지 못했습니다")
        }
    }
    func prepareNetworkImport() {
        guard !isBusy, let session else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "내 기기의 도로망 가져오기")
        panel.message = String(localized: "OSM 또는 OSM.GZ 파일을 고르세요. 압축 파일은 그대로 보관합니다. 압축을 푼 지도는 64MiB까지 읽을 수 있습니다.")
        panel.allowedContentTypes = [UTType(filenameExtension: "osm") ?? .xml, .xml, .gzip]
        panel.canChooseDirectories = false
        Task {
            guard let file = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            networkImportDraft = NetworkImportDraft(file: file)
        }
    }
    func importRouteNetwork(_ draft: NetworkImportDraft, origin: NetworkDataset.Origin, attribution: String, license: String,
        includeTransportWays: Bool = false, portionReason: String = "", calculateTrialCandidates: Bool = false,
        onTrialCandidatesReady: @escaping (TripRecallDay) -> Void = { _ in }) {
        guard let session, !isBusy else { return }
        // Dismiss before work so the root progress/cancel and recovery alert remain reachable.
        networkImportDraft = nil
        perform(cancellable: true) {
            self.activity = String(localized: "도로망 읽는 중…")
            let dataset = try await session.importNetwork(at: draft.file, origin: origin, attribution: attribution, licenseURL: license.isEmpty ? nil : license,
                includeTransportWays: includeTransportWays, expectedDigest: draft.expectedDigest)
            self.routingState = try await session.routingSnapshot()
            self.routeDatasetID = dataset.id
            self.status = String(localized: "도로망 보관 완료 · 지점 \(String(describing: dataset.nodeCount))개 · 도로 구간 \(String(describing: dataset.wayCount))개")
            if let portion = draft.portion, let day = draft.trialDay {
                guard self.session === session, self.selectedTripID == portion.tripID else { return }
                self.activity = String(localized: "선택한 부분과 원자료를 다시 대조하는 중…")
                _ = try await session.reviewRoadPortion(portion, datasetID: dataset.id, day: day, reason: portionReason)
                self.routingState = try await session.routingSnapshot()
                try await self.refreshTripWorkspaceIfLoaded()
                if self.session === session, self.selectedTripID == portion.tripID {
                    self.roadFileMapSelection = nil
                    self.status = String(localized: "선택한 부분을 검토한 경로로 저장했습니다. 나머지 구간은 그대로입니다.")
                    onTrialCandidatesReady(day)
                }
                return
            }
            if calculateTrialCandidates, let preview = draft.trial, let day = draft.trialDay {
                guard self.session === session, self.selectedTripID == preview.tripID else { return }
                self.activity = String(localized: "시험에 성공한 구간만 지도 후보로 계산 중…")
                let intervals = try await session.proposeImportedTrialRoadRoutes(preview, datasetID: dataset.id,
                    tripID: preview.tripID, analysisID: preview.analysisID, day: day)
                self.routingState = try await session.routingSnapshot()
                try await self.refreshTripWorkspaceIfLoaded()
                self.status = String(localized: "\(String(describing: day.number))일차 · 도로망 보관 · 검토 전 지도 후보 \(String(describing: intervals.count))구간 계산")
                if !intervals.isEmpty, self.session === session, self.selectedTripID == preview.tripID,
                   self.navigation == "trips" {
                    onTrialCandidatesReady(day)
                }
            }
        }
    }
    func calculateRoute() {
        guard let session, let trip = routeTripID, let movement = routeMovementID, let dataset = routeDatasetID else { return }
        perform(cancellable: true) {
            self.activity = String(localized: "위치 기록과 도로망 대조 중…")
            let allSelected = self.routeIncludedIDs == Set(self.routePoints.map(\.id))
            let proposal = try await session.proposeRoadRoute(tripID: trip, movementID: movement, datasetID: dataset, mode: self.routeMode, maximumSnapDistance: self.routeRadius, includedPointIDs: allSelected ? nil : Array(self.routeIncludedIDs))
            self.routingState = try await session.routingSnapshot()
            self.routeProposalID = proposal.id
            self.routeOptionID = self.routingState?.review(for: proposal.id)?.pathID ?? proposal.options.first?.id
            self.routeReason = ""
            self.status = proposal.unknownReason != nil ? String(localized: "연결 가능한 경로를 찾지 못했습니다 · 기록과 도로망을 확인하세요") : String(localized: "추정 경로 후보 \(String(describing: proposal.options.count))개 · 검토 필요")
        }
    }
    func selectSavedRoute() {
        routeOptionID = routeReview?.pathID ?? routeProposal?.options.first?.id
        routePointID = nil; routeReason = ""
    }
    func saveRouteReview(pathID: UUID?) {
        guard let session, let id = routeProposalID else { return }
        let expectedReviewID = routeReview?.id
        perform {
            _ = try await session.reviewRoadRoute(proposalID: id, pathID: pathID, reason: self.routeReason, expectedReviewID: expectedReviewID)
            self.routingState = try await session.routingSnapshot()
            try await self.refreshTripWorkspaceIfLoaded()
            self.routeReason = ""
            self.status = pathID == nil ? String(localized: "경로를 알 수 없음으로 변경 · 검토 기록 유지") : String(localized: "추정 경로 검토 완료 · 원본 위치 기록 유지")
        }
    }
    func exportReviewedRoute() {
        guard let session, let id = routeProposalID, !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "검토한 추정 경로 내보내기")
        panel.message = String(localized: "검토한 추정 경로와 근거 ID, 가정, 도로망 출처를 새 GeoJSON 파일로 저장합니다. 기존 파일은 덮어쓰지 않습니다.")
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        Task {
            guard let folder = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform {
                let file = try await session.exportReviewedRoadRoute(proposalID: id, to: folder)
                self.status = String(localized: "추정 경로를 내보냈습니다: \(String(describing: file.lastPathComponent))")
            }
        }
    }
}
