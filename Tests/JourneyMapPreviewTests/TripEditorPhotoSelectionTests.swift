import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// The trip editor's photos follow its dates, the owner's taps win, and 선택 되돌리기 returns to the trip as saved.
struct TripEditorPhotoSelectionTests {
    @Test func theDatesMoveTheSelectionAndTheLineCountsWhatChanges() {
        let kept = UUID(), leaving = UUID(), joining = UUID(), other = UUID()
        var selection = TripEditorPhotoSelection(saved: [kept, leaving])
        #expect(selection.summary == nil && !selection.isChanged)
        selection.periodChanged(TripPhotoPeriodDelta(inPeriodIDs: [kept, joining, other], joining: [joining], leaving: [leaving]))
        #expect(selection.photoIDs == [kept, joining])
        #expect(selection.summary == "기간 안 3장 · 새로 들어올 사진 1장 · 빠질 사진 1장")
        #expect(selection.shows(other) && selection.shows(leaving))
        // A tap wins over the dates, and stays when the dates move again.
        selection.toggle(joining)
        selection.toggle(other)
        #expect(selection.photoIDs == [kept, other])
        selection.periodChanged(TripPhotoPeriodDelta(inPeriodIDs: [kept, joining, other], joining: [joining], leaving: []))
        #expect(selection.photoIDs == [kept, leaving, other])
        #expect(selection.summary == "기간 안 3장 · 새로 들어올 사진 1장")
        // 선택 되돌리기: the trip as saved, until the dates change again.
        selection.revert()
        #expect(selection.photoIDs == [kept, leaving] && !selection.isChanged)
        #expect(selection.summary == "기간 안 3장")
        selection.periodChanged(TripPhotoPeriodDelta(inPeriodIDs: [kept, joining], joining: [joining], leaving: [leaving]))
        #expect(selection.photoIDs == [kept, joining])
        // 선택 해제 leaves none of the photos shown.
        selection.clear([kept, leaving, joining])
        #expect(selection.photoIDs.isEmpty)
    }
}
