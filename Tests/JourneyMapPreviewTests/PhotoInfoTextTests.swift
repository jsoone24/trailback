import Foundation
import Testing
import JourneyCore
@testable import Journey

/// 사진 정보 and 시간 고치기 speak in local times, trip days and plain zone names. Synthetic values only.
struct PhotoInfoTextTests {
    @Test func wallTimeReadsTheKeptStampWithoutYearOrSeconds() {
        #expect(PhotoInfoText.wallTime("2030:08:12 18:43:05") == "8월 12일 18:43")
        #expect(PhotoInfoText.wallTime("2030-01-05T07:04:00+09:00") == "1월 5일 07:04")
        #expect(PhotoInfoText.wallTime("not a time") == nil)
        #expect(PhotoInfoText.wallTime(nil) == nil)
    }

    @Test func captureLineNamesLocalTimeDayAndEstimate() {
        #expect(PhotoInfoText.captureLine("8월 12일 18:43", isLocal: true, dayNumber: 4, estimated: false) == "8월 12일 18:43 (현지) · 4일차")
        #expect(PhotoInfoText.captureLine("8월 12일 18:43", isLocal: false, dayNumber: nil, estimated: true) == "8월 12일 18:43 · 추정 시각")
    }

    @Test func dayAndTimeReadsInTheGivenZone() {
        let moment = Date(timeIntervalSince1970: 1_800_000_000) // 2027-01-15 08:00 UTC
        #expect(RecallText.dayAndTime(moment, zoneID: "UTC") == "1월 15일 08:00")
        #expect(RecallText.dayAndTime(moment, zoneID: "Asia/Tokyo") == "1월 15일 17:00")
    }

    @Test func cameraZoneShowsTheOffsetNeverUTC() {
        #expect(PhotoInfoText.cameraZone("+09:00") == "카메라 시간대 +09:00")
        #expect(PhotoInfoText.cameraZone("-05:30") == "카메라 시간대 -05:30")
        #expect(PhotoInfoText.cameraZone(nil) == "카메라 시간대 미확인")
        #expect(PhotoInfoText.cameraZone("UTC") == "카메라 시간대 미확인")
        #expect(PhotoInfoText.offsetSeconds("-05:30") == -(5 * 3600 + 1800))
        #expect(PhotoInfoText.offsetSeconds("+15:00") == nil)
    }

    @Test func estimateKindIsAPlainName() {
        #expect(PhotoInfoText.estimateKind(.recorded) == "같은 시각에 기록된 위치")
        #expect(PhotoInfoText.estimateKind(.interpolated) == "앞뒤 위치로 추정한 위치")
    }

    @Test func zoneNameCarriesCityAndOffsetNotUTC() {
        let winter = Date(timeIntervalSince1970: 1_800_000_000)
        let name = PhotoInfoText.zoneName("Pacific/Honolulu", at: winter)
        #expect(name.hasSuffix("Honolulu (-10:00)"))
        #expect(!name.contains("UTC"))
        #expect(PhotoInfoText.zoneName("UTC", at: winter) == "표준시 +00:00")
        #expect(PhotoInfoText.zoneName("Not/AZone", at: winter) == "Not/AZone")
    }

    @Test func zoneChoicesPutLikelyZonesFirstOnceAndKeepEveryOtherZone() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let choices = PhotoInfoText.zoneChoices(likely: ["Asia/Seoul", "Not/AZone", "Asia/Seoul", "Europe/Paris"], at: date)
        #expect(choices.likely == ["Asia/Seoul", "Europe/Paris"])
        #expect(!choices.others.contains("Asia/Seoul") && choices.others.contains("Asia/Tokyo"))
        #expect(choices.likely.count + choices.others.count == TimeZone.knownTimeZoneIdentifiers.count)
        let offsets = choices.others.compactMap { TimeZone(identifier: $0)?.secondsFromGMT(for: date) }
        #expect(offsets == offsets.sorted())
    }

    @Test func clockShiftEditsHoursAndMinutesAndKeepsStoredSeconds() {
        var shift = ClockShift(3725) // 1 h 2 min 5 s
        #expect(shift.hours == 1 && shift.minutes == 2 && shift.seconds == 5)
        shift.hours = -2
        #expect(shift.total == -7200 + 120 + 5)
        let back = ClockShift(-5400)
        #expect(back.hours == -1 && back.minutes == -30 && back.seconds == 0 && back.total == -5400)
        #expect(ClockShift(hours: 1).total == 3600)
    }

    @Test func clockShiftKeepsShiftsLongerThanADay() {
        let long = ClockShift(400 * 86_400 + 90)
        #expect(long.days == 400 && long.hours == 0 && long.minutes == 1 && long.seconds == 30)
        #expect(long.total == 400 * 86_400 + 90)
        let back = ClockShift(-(2 * 86_400 + 3 * 3600))
        #expect(back.days == -2 && back.hours == -3 && back.total == -(2 * 86_400 + 3 * 3600))
    }
}
