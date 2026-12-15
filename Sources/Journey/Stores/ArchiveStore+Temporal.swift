import SwiftUI
import AppKit
import JourneyCore

extension ArchiveStore {
    var evidenceSources: [EvidenceSource] { snapshot?.temporal.sources ?? [] }
    var selectedEvidence: EvidenceSource? { evidenceSources.first { $0.id == selectedEvidenceID } }
    var visibleObservations: [TrackObservation] { snapshot?.temporal.points.filter { $0.sourceID == selectedEvidenceID } ?? [] }
    var visibleSemanticIntervals: [SemanticInterval] { snapshot?.temporal.intervals.filter { $0.sourceID == selectedEvidenceID } ?? [] }
    func readRetainedVisits() {
        guard let session, let id = selectedEvidenceID else { return }
        perform {
            let count = try await session.readSemanticIntervals(sourceID: id)
            try await self.reloadSnapshot(session)
            try await self.refreshTripWorkspaceIfLoaded()
            self.status = String(localized: "보관한 원문에서 추가 방문 해석 \(String(describing: count))개를 읽었습니다.")
        }
    }
    var selectedCaptureTime: CameraClock.Resolution? {
        guard let photo = selectedPhoto else { return nil }
        return try? CameraClock.resolve(photo.metadata, parameters: snapshot?.temporal.clockParameters(for: photo.id))
    }
    var selectedPhotoMapPosition: PhotoMapPosition? {
        guard let photo = selectedPhoto else { return nil }
        return snapshot?.temporal.mapPosition(for: photo, proposal: proposedGeotag)
    }
    var selectedMapLocation: GeoCoordinate? { selectedPhotoMapPosition?.coordinate }
    var selectedMapLocationBasis: String {
        switch selectedPhotoMapPosition?.basis {
        case .proposal: String(localized: "앱이 추정한 위치")
        case .humanAnchor: String(localized: "직접 고른 위치")
        case .reviewedEstimate: selectedPhoto.flatMap { snapshot?.temporal.locationRevision(for: $0.id)?.manualAnchor?.isEstimate } == true
            ? String(localized: "바뀐 시간에 맞춰 짐작한 위치") : String(localized: "앞뒤 위치로 추정한 위치")
        case .embedded: String(localized: "사진에 기록된 GPS")
        case .unknown, nil: String(localized: "위치 정보 없음")
        }
    }

    func saveClock(photoIDs: [UUID], parameters: ClockParameters?, reason: String, onSaved: (@MainActor () -> Void)? = nil) {
        guard let session else { return }
        let previousTimes = tripPhotoTimes(Set(photoIDs))
        perform {
            self.activity = String(localized: "시간 고치는 중…")
            _ = try await session.correctClock(photoIDs: photoIDs, parameters: parameters, reason: reason)
            try await self.reloadSnapshot(session)
            if photoIDs.count == 1, self.navigation == "all",
               let id = photoIDs.first {
                self.calendarDayKey = self.photoCaptureDisplayIndex.value(for:id)?.dayKey ?? "undated"
            }
            self.proposedGeotag = nil
            try await self.refreshTripWorkspaceIfLoaded()
            self.status = String(localized: "\(String(describing: AppLanguage.photos(photoIDs.count, prefixed: true)))의 시간을 고쳤습니다")
            self.recalculateDays(of: Set(photoIDs), previousTimes: previousTimes)
            onSaved?()
        }
    }
    func tripPhotoTimes(_ ids: Set<UUID>) -> [Date] {
        tripWorkspace?.photos.filter { ids.contains($0.id) }.compactMap(\.time) ?? []
    }
    /// Sets each photo's own clock at once (nil goes back to the camera's time) and returns the
    /// settings they had, so the change can be undone. All settings are saved in one transaction,
    /// or none is. The caller reads the result back with `refreshAfterPhotoCorrection` once it has kept
    /// the undo, and recalculates the touched days once the owner has finished correcting.
    @discardableResult
    func applyClockSettings(_ settings: [UUID: ClockParameters?], reason: String) async throws -> [UUID: ClockParameters?] {
        guard let session, !settings.isEmpty else { return [:] }
        let previous = Dictionary(uniqueKeysWithValues: settings.keys.map { ($0, snapshot?.temporal.clockParameters(for: $0)) })
        try await session.correctClocks(settings, reason: reason)
        return previous
    }
    /// Reads back what a correction changed, for the map and the itinerary.
    func refreshAfterPhotoCorrection() async throws {
        guard let session else { return }
        try await self.reloadSnapshot(session)
        proposedGeotag = nil
        try await refreshTripWorkspaceIfLoaded()
    }
    /// A time correction can move photos between days, so both the days they left and the days
    /// they reached are recalculated, like a location edit; several days are recalculated in one pass that keeps
    /// every unchanged road, as photos taken out of several days are. The window stays usable meanwhile.
    func recalculateDays(of ids: Set<UUID>, previousTimes: [Date]) {
        guard let workspace = tripWorkspace, !workspace.isHistorical, selectedTripID == workspace.revision.trip.id,
              let days = try? recallDays(for: workspace) else { return }
        let times = previousTimes + tripPhotoTimes(ids)
        let touched = days.filter { day in times.contains { day.contains($0) } }
        guard !touched.isEmpty else { return }
        // One photo's new time keeps every road but its own moves; several are worked out by their days, as the
        // moves around the places they left need roads too. Queued with the other edits made while route work runs.
        let tripID = workspace.revision.trip.id
        if touched.count == 1, ids.count == 1 { recalculateSoon(photos: ids, previousTimes: previousTimes, tripID: tripID) }
        else { recalculateSoon(photos: [], days: touched, tripID: tripID) }
    }
    /// Taken at once: while other work runs (photos taken out, the route worked out again) it goes in once
    /// that work ends, and a second click on the same earlier time meanwhile adds nothing.
    func restoreClock(_ revision: ClockRevision) {
        guard !clockRestoresWaiting.contains(revision.id) else { return }
        clockRestoresWaiting.insert(revision.id)
        afterOwnerWork(String(localized: "진행 중인 작업이 끝나면 사진 시간을 되돌립니다…")) { store in
            store.clockRestoresWaiting.remove(revision.id)
            // A set-aside placeholder time keeps its reason, so the photo is the placeholder rule's again and can be estimated.
            let setAside = revision.parameters?.setsRecordedTimeAside == true
            store.saveClock(photoIDs: [revision.photoID], parameters: revision.parameters,
                reason: setAside ? revision.reason : "이전 시간으로 되돌림\n\(revision.id.uuidString)")
        }
    }
    func proposeLocation() {
        guard let session, let photo = selectedPhoto, let sourceID = selectedEvidenceID else { return }
        perform {
            self.activity = String(localized: "시간과 GPS를 맞춰 보는 중…")
            self.proposedGeotag = try await session.proposeGeotag(photoID: photo.id, sourceID: sourceID)
        }
    }
    func acceptLocationProposal() {
        guard let session, let proposal = proposedGeotag else { return }
        perform {
            try await session.acceptGeotag(proposal)
            try await self.reloadSnapshot(session)
            self.proposedGeotag = nil
            self.status = String(localized: "추정 위치로 옮겼습니다")
            try await self.refreshTripWorkspaceIfLoaded()
            self.recalculateRoutes(of: [proposal.photoID])
            if self.selectedPhotoID == proposal.photoID {
                self.aiInputIsCurrent = false; self.aiInputNotice = String(localized: "사진 위치가 바뀌었습니다. 현재 자료로 새 분석을 준비하세요.")
            }
        }
    }
    func restoreEmbeddedGPS() {
        guard let session, let photo = selectedPhoto else { return }
        perform {
            try await session.restoreEmbeddedLocation(photoID: photo.id)
            try await self.reloadSnapshot(session)
            self.proposedGeotag = nil
            self.status = String(localized: "사진의 GPS 위치로 되돌렸습니다")
            try await self.refreshTripWorkspaceIfLoaded()
            self.recalculateRoutes(of: [photo.id])
            if self.selectedPhotoID == photo.id {
                self.aiInputIsCurrent = false; self.aiInputNotice = String(localized: "사진 위치가 바뀌었습니다. 현재 자료로 새 분석을 준비하세요.")
            }
        }
    }
    func exportSelectedSidecar() {
        guard let session, let photo = selectedPhoto, !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "별도 XMP로 내보내기")
        panel.message = String(localized: "현재 시간·위치와 원래 GPS(있는 경우)를 구분해 새 XMP에 저장합니다. 다른 앱은 XMP의 현재 위치를 읽을 수 있습니다. Trailback는 원본을 덮어쓰지 않습니다.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "XMP 내보내기")
        Task {
            guard let folder = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform {
                self.activity = String(localized: "XMP 내보내는 중…")
                let file = try await session.exportSidecar(photoID: photo.id, to: folder)
                self.status = String(localized: "XMP 파일을 내보냈습니다: \(String(describing: file.lastPathComponent))")
            }
        }
    }
    func exportSelectedEvidence() {
        guard let session, let source = selectedEvidence, !isBusy else { return }
        let panel = NSOpenPanel()
        panel.title = String(localized: "원본 위치 자료 내보내기")
        panel.message = String(localized: "보관된 원본 GPX·JSON을 새 파일로 저장합니다.")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        Task {
            guard let folder = await FilePanel.url(from: panel), panelChoiceGoesAhead(madeFor: session) else { return }
            perform {
                let file = try await session.exportRawEvidence(sourceID: source.id, to: folder)
                self.status = String(localized: "원본 위치 자료를 내보냈습니다: \(String(describing: file.lastPathComponent))")
            }
        }
    }
}
