#if canImport(AppKit)
import AppKit
#endif
import Foundation
import Testing
@testable import Journey

/// 새 묶음: a new block always asks which photos first. The range runs from the anchor to an end the
/// owner moves with ↑/↓ or ⇧-click; Return asks for the block only while the day would make it, and
/// Esc leaves without anything made. Synthetic ids only.
@MainActor struct ItineraryNewRunTests {
    private let order = (0..<6).map { _ in UUID() }

    @Test func theRangeRunsFromTheAnchorToTheEndTheOwnerMoves() {
        let step = ItineraryNewRunStep()
        step.start(anchor: order[2], end: order[3], day: "day-1", order: order)
        #expect(step.isActive && step.range == [order[2], order[3]])
        // ↓ then ↑ ↑ ↑: the end walks past the anchor, and the range follows it either way.
        #expect(step.press(125))
        #expect(step.range == Array(order[2...4]))
        step.step(-3)
        #expect(step.range == [order[1], order[2]])
        // Never past the day's first or last photo.
        step.step(-10)
        #expect(step.range == Array(order[0...2]))
        step.step(10)
        #expect(step.range == Array(order[2...5]))
        // ⇧-click on a photo of the day ends the range there; one of no other day's order is ignored.
        #expect(step.extend(to: order[0]))
        #expect(step.range == Array(order[0...2]))
        #expect(!step.extend(to: UUID()))
        // No end given: the anchor alone.
        step.start(anchor: order[4], day: "day-1", order: order)
        #expect(step.range == [order[4]])
    }

    @Test func returnAsksForTheBlockOnlyWhileTheDayWouldMakeItAndEscLeaves() {
        let step = ItineraryNewRunStep()
        step.start(anchor: order[1], end: order[2], day: "day-1", order: order)
        step.refusal = "이미 한 묶음입니다."
        #expect(step.press(36))
        #expect(step.commitToken == 0 && step.isActive)
        step.refusal = nil
        #expect(step.press(36))
        #expect(step.commitToken == 1)
        // Esc: nothing chosen any more, and nothing is asked for.
        #expect(step.press(53))
        #expect(!step.isActive && step.range.isEmpty && step.dayID == nil)
        step.commit()
        #expect(step.commitToken == 1)
        // Other keys pass on.
        #expect(!step.press(0))
        // An anchor outside the day's photos starts nothing.
        step.start(anchor: UUID(), day: "day-1", order: order)
        #expect(!step.isActive)
    }

    @Test func whileTheRangeIsChosenTheItineraryMarksItAsPicked() {
        let state = RecallItineraryState()
        state.picked = [order[5]]
        #expect(state.shownPicked == [order[5]])
        state.newRun.start(anchor: order[0], end: order[1], day: "day-1", order: order)
        #expect(state.shownPicked == [order[0], order[1]])
        state.newRun.cancel()
        // The photos ⌘-picked before stay picked.
        #expect(state.shownPicked == [order[5]] && state.picked == [order[5]])
    }

    @Test func theRangeFollowsTheDaysPhotosWhenTheyChange() {
        let step = ItineraryNewRunStep()
        step.start(anchor: order[1], end: order[4], day: "day-1", order: order, in: nil)
        #expect(step.range.count == 4)
        // A photo inside the range leaves the day: the range and its count follow at once.
        step.refresh(order: order.filter { $0 != order[2] })
        #expect(step.range == [order[1], order[3], order[4]] && step.rangeSet == Set(step.range))
        // The other end leaves: the range comes back to the anchor.
        step.refresh(order: [order[0], order[1], order[3]])
        #expect(step.range == [order[1]])
        // The anchor leaves: the step ends, and nothing is asked for.
        step.refresh(order: [order[0], order[3]])
        #expect(!step.isActive && step.range.isEmpty && step.rangeSet.isEmpty)
    }

    @Test func anotherDayOrAFieldThatEditsLetsTheStepOrItsKeysGo() {
        let step = ItineraryNewRunStep()
        step.start(anchor: order[0], day: "day-1", order: order, in: nil)
        step.cancel(unlessOn: "day-1")
        #expect(step.isActive)
        step.cancel(unlessOn: "day-2")
        #expect(!step.isActive)
        // A time being typed (a date picker) or a text field keeps Return, Esc and the arrows; the
        // itinerary itself, or a list, gives them to the step.
        #expect(!ItineraryNewRunStep.takesKeys(over: NSDatePicker()))
        #expect(!ItineraryNewRunStep.takesKeys(over: NSTextView()))
        #expect(!ItineraryNewRunStep.takesKeys(over: NSStepper()))
        #expect(ItineraryNewRunStep.takesKeys(over: NSView()))
        #expect(ItineraryNewRunStep.takesKeys(over: NSTableView()))
        #expect(ItineraryNewRunStep.takesKeys(over: nil))
    }
}
