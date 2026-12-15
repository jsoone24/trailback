import SwiftUI
import AppKit
import JourneyCore

extension ArchiveStore {
    var hasUnsavedPlannerEdits: Bool { plannerRecoveryDraft?.isDirty == true }
    func resetPlanner() {
        plannerCalendarMove = nil
        plannerWorkspace = nil; plannerLoadedTripID = nil; plannerDate = Date(); plannerResearch = []; plannerEditorDraft = nil; plannerRecoveryDraft = nil
        plannerNotice = ""; plannerError = ""; plannerWantsToQuit = false; showsPlannerCloseConfirmation = false
    }
    func createPlannedTrip() {
        let now = Date()
        tripDraft = TripDraft(existing: nil, start: now, end: now.addingTimeInterval(2 * 86400), photos: [], sources: [], destinationNavigation: "planner")
    }
    func editPlannedTrip() {
        guard let revision = plannerWorkspace?.tripRevision else { return }
        tripDraft = TripDraft(existing: revision, start: revision.trip.start, end: revision.trip.end, photos: [], sources: [], destinationNavigation: "planner")
    }
    func loadPlanner() {
        guard !isBusy, let session else { return }
        if selectedTripID == nil { selectedTripID = trips.first?.trip.id }
        guard let id = selectedTripID else { return }
        plannerLoadedTripID = id
        perform {
            do {
                let workspace = try await session.itineraryWorkspace(tripID: id)
                self.plannerWorkspace = workspace
                self.plannerResearch = try await session.knowledgeSnapshot().items(tripID: id)
                let first = self.plannerCalendar?.periodStart ?? workspace.tripRevision.trip.start
                let last = self.plannerCalendar?.periodEnd ?? workspace.tripRevision.trip.end
                if self.plannerDate < first || self.plannerDate > last { self.plannerDate = first }
                self.plannerError = ""
            } catch { self.plannerError = error.localizedDescription }
        }
    }
    func plannerTripChanged() { plannerWorkspace = nil; plannerLoadedTripID = nil; plannerNotice = ""; plannerError = ""; loadPlanner() }
    func previewPlannerCalendarMove() {
        guard !isBusy, let session, let id = plannerWorkspace?.tripRevision.trip.id else { return }
        if hasUnsavedPlannerEdits { editPlannerItem(); return }
        perform {
            self.activity = String(localized: "계획 날짜를 비교하는 중…"); self.plannerError = ""
            do { self.plannerCalendarMove = try await session.previewItineraryCalendarMove(tripID: id) }
            catch { self.plannerError = error.localizedDescription }
        }
    }
    func applyPlannerCalendarMove(_ preview: ItineraryCalendarMove) {
        guard !isBusy, let session, !hasUnsavedPlannerEdits else { return }
        perform {
            self.activity = String(localized: "새 기간에 계획을 저장하는 중…"); self.plannerError = ""
            do {
                _ = try await session.moveItineraryCalendar(tripID: preview.source.tripID,
                    expectedRevisionID: preview.source.id, expectedTripRevisionID: preview.destination.id)
                self.plannerCalendarMove = nil
                self.plannerDate = preview.destination.trip.start
                self.plannerNotice = String(localized: "계획을 새 기간으로 옮겼습니다. 이전 날짜와 내용은 계획 이력에서 복원할 수 있습니다.")
                do { self.plannerWorkspace = try await session.itineraryWorkspace(tripID: preview.source.tripID) }
                catch { self.plannerNotice = String(localized: "날짜 이동은 저장됐지만 화면을 불러오지 못했습니다. 계획을 새로고침해 확인하세요.") }
            } catch { self.plannerError = error.localizedDescription }
        }
    }
    func editPlannerItem(_ existing: ItineraryItemDraft? = nil) {
        if hasUnsavedPlannerEdits, let recovery = plannerRecoveryDraft { plannerEditorDraft = recovery; return }
        guard let workspace = plannerWorkspace else { return }
        let basis = plannerCalendar?.timeZoneID ?? workspace.tripRevision.trip.timeZoneID
        let selectedDay = JournalText.day(plannerDate, zoneID: basis)
        let editorDate = JournalText.date(selectedDay, zoneID: basis) ?? plannerDate
        let draft = ItineraryEditorDraft(workspace: workspace, day: editorDate, existing: existing)
        plannerRecoveryDraft = draft; plannerEditorDraft = draft; plannerError = ""
    }
    func requestPlannerClose(quit: Bool = false) {
        plannerWantsToQuit = quit
        if hasUnsavedPlannerEdits { plannerEditorDraft = plannerRecoveryDraft; showsPlannerCloseConfirmation = true }
        else { finishPlannerClose(quit: quit) }
    }
    func discardPlannerEdits() { showsPlannerCloseConfirmation = false; finishPlannerClose(quit: plannerWantsToQuit) }
    private func finishPlannerClose(quit: Bool) {
        let wasPresented = plannerEditorDraft != nil
        plannerWantsToQuit = quit; plannerEditorDraft = nil; plannerRecoveryDraft = nil; plannerError = ""
        if quit && !wasPresented { plannerEditorDidDismiss() }
    }
    func plannerEditorDidDismiss() {
        guard plannerWantsToQuit, !hasUnsavedPlannerEdits else { return }
        plannerWantsToQuit = false; NSApp.terminate(nil)
    }
    func savePlannerEditor() {
        guard let session, let draft = plannerRecoveryDraft else { return }
        perform {
            self.plannerError = ""
            do {
                let item = try draft.input(); var items = draft.baseItems
                if let index = items.firstIndex(where: { $0.id == item.id }) { items[index] = item } else { items.append(item) }
                let saved: ItineraryRevision
                if let basis = draft.discoveryBasis, let candidateID = draft.discoveryCandidateID {
                    saved = try await session.savePlanningDiscoveryCandidate(basis, candidateID: candidateID, item: item,
                        preservingCalendarOf: draft.preservingCalendarOf)
                } else {
                    saved = try await session.saveItinerary(tripID: draft.trip.id, expectedRevisionID: draft.expectedRevisionID, items: items,
                        preservingCalendarOf: draft.preservingCalendarOf, expectedTripRevisionID: draft.expectedTripRevisionID)
                }
                draft.didSave(saved)
                self.plannerDate = JournalText.date(item.day, zoneID: draft.trip.timeZoneID) ?? self.plannerDate
                self.plannerNotice = String(localized: "일정을 저장했습니다. 실제 방문 기록과는 별도로 보관합니다.")
                let quit = self.plannerWantsToQuit
                do { self.plannerWorkspace = try await session.itineraryWorkspace(tripID: draft.trip.id) }
                catch { self.plannerNotice = String(localized: "일정은 저장됐지만 화면을 불러오지 못했습니다. 계획을 새로고침해 확인하세요.") }
                self.finishPlannerClose(quit: quit)
            } catch { self.plannerError = error.localizedDescription; self.plannerWantsToQuit = false }
        }
    }
    func reorderPlannerItem(_ id: UUID, by offset: Int) {
        guard let revision = plannerWorkspace?.revision, let item = revision.items.first(where: { $0.id == id }) else { return }
        var items = revision.items.map(\.draft)
        let indices = items.indices.filter { items[$0].day == item.draft.day }
        guard let index = indices.firstIndex(where: { items[$0].id == id }), indices.indices.contains(index + offset) else { return }
        items.swapAt(indices[index], indices[index + offset]); savePlannerItems(items, revision: revision)
    }
    func removePlannerItem(_ id: UUID) {
        guard let revision = plannerWorkspace?.revision else { return }
        savePlannerItems(revision.items.map(\.draft).filter { $0.id != id }, revision: revision)
    }
    func confirmPlannerBasis() {
        guard !isBusy, let workspace = plannerWorkspace, let revision = workspace.revision else { return }
        if hasUnsavedPlannerEdits { editPlannerItem(); return }
        if workspace.requiresCalendarReview { previewPlannerCalendarMove(); return }
        savePlannerItems(revision.items.map(\.draft), revision: revision, preserveCalendar: false)
    }
    private func savePlannerItems(_ items: [ItineraryItemDraft], revision: ItineraryRevision, preserveCalendar: Bool = true) {
        guard let session else { return }
        perform {
            self.plannerError = ""
            do {
                _ = try await session.saveItinerary(tripID: revision.tripID, expectedRevisionID: revision.id, items: items,
                    preservingCalendarOf: preserveCalendar && self.plannerWorkspace?.isTripStale == true ? revision.id : nil,
                    expectedTripRevisionID: self.plannerWorkspace?.tripRevision.id)
                self.plannerNotice = String(localized: "계획을 저장했습니다. 이전 계획은 이력에서 복원할 수 있습니다.")
                do { self.plannerWorkspace = try await session.itineraryWorkspace(tripID: revision.tripID) }
                catch { self.plannerNotice = String(localized: "변경은 저장됐지만 화면을 불러오지 못했습니다. 계획을 새로고침해 확인하세요.") }
            } catch { self.plannerError = error.localizedDescription }
        }
    }
    func restorePlanner(_ revision: ItineraryRevision) {
        guard let session, let current = plannerWorkspace?.revision else { return }
        perform {
            self.plannerError = ""
            do {
                _ = try await session.restoreItineraryRevision(revisionID: revision.id, expectedRevisionID: current.id)
                self.plannerNotice = String(localized: "이전 계획을 새 버전으로 복원했습니다. 실제 여행 기록은 바뀌지 않습니다.")
                do { self.plannerWorkspace = try await session.itineraryWorkspace(tripID: revision.tripID) }
                catch { self.plannerNotice = String(localized: "복원은 저장됐지만 화면을 불러오지 못했습니다. 계획을 새로고침해 확인하세요.") }
            } catch { self.plannerError = error.localizedDescription }
        }
    }
}
