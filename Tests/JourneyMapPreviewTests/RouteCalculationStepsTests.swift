import Foundation
import Testing
@testable import Journey
@testable import JourneyCore

/// Each line of a 경로 다시 찾기 names its trip, says which of the steps that run this time it is at in
/// the owner's words, and how far it has got as a percentage; the count behind it is the line's help.
struct RouteCalculationStepsTests {
    @Test func theWholeTripNumbersEveryStepItRuns() {
        var steps = RouteCalculationSteps(scope: .wholeTrip, trip: "합성 여행", readsScenes: true)
        #expect(steps.steps == [.analysis, .mapData, .regionalRoads, .receivedPhotos, .ownerRoads, .routeFirst, .railLines, .placeNames, .landmarks, .scenes])
        #expect(steps.line(.analysis) == "합성 여행 · 경로 찾는 중 1/10 · 사진에서 이동 찾는 중")
        // No photo left to read, and no journey to match: the steps after them move up.
        steps.skip(.scenes)
        steps.skip(.routeFirst)
        #expect(steps.line(.railLines, done: 3, total: 8) == "합성 여행 · 경로 찾는 중 6/8 · 기차 이동 찾는 중 · 37%")
        #expect(steps.detail(.railLines, done: 3, total: 8) == "구간 3/8")
        #expect(steps.line(.placeNames, done: 40, total: 120) == "합성 여행 · 경로 찾는 중 7/8 · 장소 이름 찾는 중 · 33%")
        #expect(steps.detail(.placeNames, done: 40, total: 120) == "장소 40/120")
        #expect(steps.line(.landmarks, done: 3, total: 9) == "합성 여행 · 경로 찾는 중 8/8 · 명소 찾는 중 · 33%")
        #expect(steps.detail(.landmarks, done: 3, total: 9) == "지역 3/9")
        #expect(steps.position(of: .routeFirst) == nil)
        let reading = RouteCalculationSteps(scope: .wholeTrip, readsScenes: false)
        #expect(reading.line(.routeFirst, done: 120, total: 310) == "경로 찾는 중 6/9 · 도로에 맞추는 중 · 38%")
        #expect(reading.detail(.routeFirst, done: 120, total: 310) == "여정 120/310")
    }

    @Test func oneDayAndOnePhotoNumberOnlyTheirOwnSteps() {
        let day = RouteCalculationSteps(scope: .day, readsScenes: true)
        #expect(day.steps == [.analysis, .regionalRoads, .ownerRoads, .railLines, .placeNames, .landmarks, .scenes])
        // A day whose analysis is current only matches its roads again.
        let current = RouteCalculationSteps(scope: .day, analyzes: false, readsScenes: false)
        #expect(current.line(.regionalRoads, done: 5, total: 20) == "경로 찾는 중 1/5 · 도로에 맞추는 중 · 25%")
        #expect(current.detail(.regionalRoads, done: 5, total: 20) == "요청 5/20")
        let photo = RouteCalculationSteps(scope: .photo, readsScenes: true)
        #expect(photo.steps == [.analysis, .regionalRoads, .ownerRoads, .railLines, .placeNames, .landmarks])
        #expect(photo.line(.ownerRoads) == "경로 찾는 중 3/6 · 도로에 맞추는 중")
    }

    @Test func aSavedHopSaysItsOwnSteps() {
        let road = RouteCalculationSteps(scope: .savedHop(findsRoad: true), trip: "", readsScenes: false)
        #expect(road.line(.hopRoad) == "고른 수단으로 다시 그리는 중 1/2 · 도로에 맞추는 중")
        let train = RouteCalculationSteps(scope: .savedHop(findsRoad: false), readsScenes: false)
        #expect(train.line(.hopRails) == "고른 수단으로 다시 그리는 중 1/1 · 기차 이동 찾는 중")
    }

    @Test func countsStayInsideTheirTotal() {
        let steps = RouteCalculationSteps(scope: .wholeTrip, readsScenes: true)
        #expect(steps.line(.mapData, done: 14, total: 12).hasSuffix("도로 지도 받는 중 · 100%"))
        #expect(steps.detail(.mapData, done: 14, total: 12) == "지역 12/12")
        #expect(steps.line(.mapData, done: 3, total: 0) == "경로 찾는 중 2/10 · 도로 지도 받는 중")
        #expect(steps.detail(.mapData, done: 3, total: 0) == nil)
        #expect(RouteCalculationSteps.fraction(done: 3, total: 12) == 0.25)
        #expect(RouteCalculationSteps.fraction(done: 3, total: 0) == nil)
        #expect(steps.line(.receivedPhotos, doing: "받은 사진을 추정한 시각에 놓는 중") == "경로 찾는 중 4/10 · 받은 사진을 추정한 시각에 놓는 중")
    }

    @Test func aLinesHelpLeavesWithItsLine() {
        let help = RouteCalculationSteps.LineHelp(line: "경로 찾는 중 3/8 · 도로에 맞추는 중 · 25%", help: "요청 5/20")
        #expect(help.help(for: "경로 찾는 중 3/8 · 도로에 맞추는 중 · 25%") == "요청 5/20")
        #expect(help.help(for: "사진 가져오는 중…").isEmpty)
    }

    @Test func aStreamOfCountsIsShownAFewTimesASecond() {
        let steps = RouteCalculationSteps(scope: .wholeTrip, readsScenes: true)
        let t = Date(timeIntervalSince1970: 0)
        func shown(_ step: RouteCalculationSteps.Step, _ done: Int?, _ total: Int?, at seconds: TimeInterval,
            run: UUID = steps.run, doing: String? = nil) -> RouteCalculationSteps.Shown {
            .init(run: run, step: step, doing: doing, done: done, total: total, at: t.addingTimeInterval(seconds))
        }
        let first = shown(.railLines, 10, 1_000, at: 0)
        #expect(RouteCalculationSteps.shows(first, after: nil))
        // The same whole percent a moment later waits; a new percent, a quarter second, or the end does not.
        #expect(!RouteCalculationSteps.shows(shown(.railLines, 11, 1_000, at: 0.1), after: first))
        #expect(RouteCalculationSteps.shows(shown(.railLines, 20, 1_000, at: 0.1), after: first))
        #expect(RouteCalculationSteps.shows(shown(.railLines, 11, 1_000, at: 0.3), after: first))
        #expect(RouteCalculationSteps.shows(shown(.railLines, 1_000, 1_000, at: 0.01), after: first))
        // Another step, another part of a step or another calculation is shown at once.
        #expect(RouteCalculationSteps.shows(shown(.routeFirst, nil, nil, at: 0.01), after: first))
        #expect(RouteCalculationSteps.shows(shown(.railLines, 11, 1_000, at: 0.01, doing: "다른 일"), after: first))
        #expect(RouteCalculationSteps.shows(shown(.railLines, 11, 1_000, at: 0.01, run: UUID()), after: first))
    }
}

