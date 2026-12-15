import Foundation
import Testing
@testable import JourneyCore

struct ItineraryCheckTests {
    func item(_ hour: Double, duration: Double, optional: Bool = false, kind: ItineraryItemKind = .place) -> ItineraryItemDraft {
        ItineraryItemDraft(day: "1970-01-01", kind: kind, title: "합성 일정", start: Date(timeIntervalSince1970: hour * 3600), end: Date(timeIntervalSince1970: (hour + duration) * 3600), isOptional: optional)
    }
    @Test func overlapsDistinguishOptionalAlternativesAndKeepTouchingWindowsSeparate() {
        let first = item(0, duration: 2), second = item(1, duration: 1), next = item(2, duration: 1)
        let optional = item(1.5, duration: 0.25, optional: true)
        let report = ItineraryChecks.assess([first, second, next, optional])
        #expect(report.overlaps.count == 3)
        #expect(report.overlaps.filter { !$0.involvesOptionalItem }.count == 1)
        #expect(report.overlaps.filter { $0.involvesOptionalItem }.count == 2)
        #expect(report.overlaps.allSatisfy { !$0.itemIDs.contains(next.id) })
        #expect(report.unverifiedAvailabilityItemIDs.count == 4 && report.unknownTravelTimeItemIDs.isEmpty)
        #expect(!report.hasMoreOverlaps && !report.inputWasTruncated)
        let reordered = ItineraryChecks.assess([optional, next, first, second])
        #expect(reordered.overlaps == report.overlaps)
    }
    @Test func unknownInvalidOvernightAndBoundedReportsNeverInventFeasibility() {
        let overnight = item(23, duration: 3, kind: .transport)
        var following = item(24, duration: 1); following.day = "1970-01-02"
        let unscheduled = ItineraryItemDraft(day: "1970-01-02", kind: .reservation, title: "확인 전 메모")
        var invalid = item(1, duration: 1); invalid.end = nil
        let report = ItineraryChecks.assess([overnight, following, unscheduled, invalid])
        #expect(report.overlaps.count == 1 && report.unscheduledItemIDs == [unscheduled.id] && report.invalidWindowItemIDs == [invalid.id])
        #expect(report.unknownTravelTimeItemIDs == [overnight.id])
        let crowded = [item(0, duration: 3), item(0.5, duration: 3), item(1, duration: 3)]
        let bounded = ItineraryChecks.assess(crowded, maximumOverlaps: 1)
        #expect(bounded.overlaps.count == 1 && bounded.hasMoreOverlaps)
        #expect(ItineraryChecks.assess(crowded, maximumOverlaps: 0).hasMoreOverlaps)
        let tooMany = (0...2000).map { _ in ItineraryItemDraft(day: "1970-01-01", kind: .note, title: "Bounded input") }
        let clipped = ItineraryChecks.assess(tooMany)
        #expect(clipped.inputWasTruncated && clipped.unscheduledItemIDs.count == 2000)
    }
}
