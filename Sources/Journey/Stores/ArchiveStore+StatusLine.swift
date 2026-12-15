import Foundation
import JourneyCore

/// A failure reported on the one status line: the line's text and the owner-facing error behind it.
struct StatusFailure: Equatable {
    let status: String
    let text: OwnerErrorText
    /// What could not be done, the title of the alert behind "자세히".
    var title = ArchiveStore.genericFailureTitle
}

extension ArchiveStore {
    /// Reports a failure of background work on the status line in Korean. What to do next, the
    /// recovery action and the untranslated text wait behind the line's "자세히".
    func reportOnStatusLine(_ what: String, _ error: any Error) {
        let text = OwnerErrorText(error)
        // Callers pass the Korean phrase (the suffix check below reads it); it is shown in the app's language.
        let shown = String(localized: String.LocalizationValue(what))
        status = "\(shown) · \(text.message)"
        // A line that says what could not be done titles the alert behind 자세히 the same way.
        statusFailure = what.hasSuffix("못했습니다") ? StatusFailure(status: status, text: text, title: shown)
            : StatusFailure(status: status, text: text)
    }

    /// The failure behind the status line, while the line still shows it.
    var currentStatusFailure: OwnerErrorText? {
        guard let failure = statusFailure, failure.status == status else { return nil }
        return failure.text
    }

    /// Opens the usual error alert for the status line's failure: what to do next, its recovery
    /// action, and "기술 정보 복사" for the untranslated text.
    func showStatusFailure() {
        guard let text = currentStatusFailure else { return }
        errorTitle = statusFailure?.title ?? Self.genericFailureTitle
        errorMessage = text.alertText; errorTechnical = text.technical ?? ""; errorRecovery = text.recovery
        showsError = true
        dismissStatusFailure()
    }

    /// Takes a failure off the status line once the owner has read it or moved to another screen
    /// or trip, so the line can show running work and its "멈추기" again.
    func dismissStatusFailure() {
        guard currentStatusFailure != nil else { return }
        status = ""; statusFailure = nil
    }

    /// The trip screen shows a trip other than the selected one, or none: the selection changed
    /// while a task held the library, when a trip cannot be opened.
    var tripScreenAwaitsItsTrip: Bool {
        navigation == "trips" && !trips.isEmpty && (tripWorkspace == nil || tripWorkspace?.revision.trip.id != selectedTripID)
    }

    /// What holds for the open trip for as long as it is on screen. It is not a message that
    /// passes: the status line shows it whenever it has nothing newer to say.
    var tripStandingNotice: String? {
        guard navigation == "trips" else { return nil }
        if case .failed(let reason) = recallOpening { return String(localized: "여행 자료를 모두 확인하지 못했습니다 · \(String(describing: reason))") }
        if !recallChronologyError.isEmpty { return String(localized: "현지 시간대를 불러오지 못해 여행의 지정 시간대로 표시합니다 · \(String(describing: recallChronologyError))") }
        guard let workspace = tripWorkspace, workspace.revision.trip.id == selectedTripID else { return nil }
        // Roads wait for a current 경로 다시 찾기; the line says so. After a save or an import the app
        // starts that run itself, so the line says it is under way rather than asking for the button.
        if workspace.analysis == nil { return String(localized: "아직 도로를 따라 그리지 않았습니다 · ‘경로 다시 찾기’를 누르세요") }
        guard workspace.isAnalysisStale else { return nil }
        // The trip's analysis signature covers its photos, location records, name, dates and the
        // analysis version, so the line names no single cause. Only a route run on the task line counts as busy.
        return isBusy && taskRouteRun != nil ? String(localized: "경로를 다시 찾는 중입니다")
            : String(localized: "경로를 그린 뒤 여행이 바뀌었습니다 · ‘경로 다시 찾기’로 새로 그리세요")
    }

    /// The import report closed: a new trip asked for from it opens now, one sheet after the other.
    func importReportDidDismiss() {
        guard opensTripAfterReport else { return }
        // Moving to the trips clears the closed report, so the imported photo is read first.
        let anchor = importReport.flatMap(unassignedImportedPhoto)
        opensTripAfterReport = false
        navigation = "trips"; editTrip(around: anchor)
    }
}
