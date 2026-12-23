import Foundation
import Testing
@testable import Journey
import JourneyCore

/// The itinerary's own words for a day: a photo group's span, a time zone change and the line that
/// asks for the day's record. Synthetic times only.
struct ItineraryDayTextTests {
    private let start = Date(timeIntervalSince1970: 1_781_561_600)

    @Test func groupSpanShowsBothTimesAndWholeMinutes() {
        let end = start.addingTimeInterval(88 * 60)
        #expect(RecallGroupSpan.times(start, end, zoneID: "UTC") == "22:13–23:41")
        #expect(RecallGroupSpan.length(start, end) == "1시간 28분")
        #expect(RecallGroupSpan.length(start, start.addingTimeInterval(120 * 60)) == "2시간")
        #expect(RecallGroupSpan.length(start, start.addingTimeInterval(28 * 60 + 59)) == "28분")
    }

    @Test func groupSpanOfOneMomentIsOneTimeAndNoLength() {
        #expect(RecallGroupSpan.times(start, start.addingTimeInterval(20), zoneID: "UTC") == "22:13")
        #expect(RecallGroupSpan.length(start, start.addingTimeInterval(59)) == nil)
        #expect(RecallGroupSpan.times(nil, start, zoneID: "UTC") == nil)
        #expect(RecallGroupSpan.length(start, nil) == nil)
    }

    @Test func zoneShiftReadsAsHoursAndMinutes() {
        #expect(RecallZoneName.shift(seconds: -8 * 3600) == "−8시간")
        #expect(RecallZoneName.shift(seconds: 5 * 3600 + 1800) == "+5시간 30분")
        #expect(RecallZoneName.shift(seconds: 1800) == "+30분")
        #expect(RecallZoneName.shift(seconds: 0) == "시차 없음")
    }

    @Test func photoLineDoesNotRepeatTheGroupStart() {
        #expect(RecallPhotoLine.text(place: nil, time: "06:45", groupStart: "06:45", note: nil) == nil)
        #expect(RecallPhotoLine.text(place: nil, time: "06:45", groupStart: "06:45", note: "촬영 시간대 미확인") == "촬영 시간대 미확인")
        #expect(RecallPhotoLine.text(place: nil, time: "07:02", groupStart: "06:45", note: nil) == "07:02")
        #expect(RecallPhotoLine.text(place: "시험 광장", time: "06:45", groupStart: "06:45", note: "직접 고친 시각") == "시험 광장 · 직접 고친 시각")
        // A group whose line shows no time keeps the photo's own.
        #expect(RecallPhotoLine.text(place: nil, time: "06:45", groupStart: nil, note: nil) == "06:45")
        #expect(RecallPhotoLine.text(place: nil, time: nil, groupStart: "06:45", note: nil) == "시각 미확인")
        #expect(RecallPhotoLine.text(place: "  ", time: "06:45", groupStart: "06:45", note: "") == nil)
    }

    @Test func hopCaptionKeepsTimesAndDistanceWhole() {
        let end = start.addingTimeInterval(31 * 60)
        #expect(RecallHopCaption.times(start, end, zoneID: "UTC") == "22:13 → 22:44")
        #expect(RecallHopCaption.times(start, start.addingTimeInterval(20), zoneID: "UTC") == "22:13")
        // Each end in its own zone, and the home zone's time beside a local one that differs.
        #expect(RecallHopCaption.times(start, end, zoneID: "UTC", endZoneID: "Asia/Seoul") == "22:13 → 07:44")
        #expect(RecallText.time(start, zoneID: "Asia/Manila", home: "Asia/Seoul") == "06:13 (서울 07:13)")
        #expect(RecallText.time(start, zoneID: "Asia/Tokyo", home: "Asia/Seoul") == "07:13")
        #expect(RecallText.homeTime(start, zoneID: "Asia/Karachi", home: "Asia/Seoul") == "서울 07:13")
        #expect(RecallHopCaption.text(times: "22:13 → 22:44", places: "가 → 나", distance: "7.8km") == "22:13 → 22:44 · 가 → 나 · 7.8km")
    }

    @Test func aDayRecordKeepsTheAppsTitleOutWhateverNumberTheDayHadThen() {
        #expect(RecallText.isAutomaticDayTitle("합성 여행 · 5일차 · 2026-06-15", tripTitle: "합성 여행", date: "2026-06-15"))
        #expect(RecallText.isAutomaticDayTitle("합성 여행 · 2026-06-15", tripTitle: "합성 여행", date: "2026-06-15"))
        #expect(!RecallText.isAutomaticDayTitle("합성 여행 · 첫날 · 2026-06-15", tripTitle: "합성 여행", date: "2026-06-15"))
        #expect(!RecallText.isAutomaticDayTitle("합성 여행 · 5일차 · 2026-06-16", tripTitle: "합성 여행", date: "2026-06-15"))
        #expect(!RecallText.isAutomaticDayTitle("아덴베일에 도착한 날", tripTitle: "합성 여행", date: "2026-06-15"))
    }

    @Test func invitationUsesOnlyWhatTheDayKnows() {
        #expect(RecallDayInvitation.text(from: "가", to: "나", photos: 12) == "가에서 시작해 나까지 · 사진 12장 · 이날의 기록을 적어 보세요")
        #expect(RecallDayInvitation.text(from: "가", to: "가", photos: 3) == "가 · 사진 3장 · 이날의 기록을 적어 보세요")
        #expect(RecallDayInvitation.text(from: nil, to: "나", photos: 1) == "나 · 사진 1장 · 이날의 기록을 적어 보세요")
        #expect(RecallDayInvitation.text(from: nil, to: nil, photos: 5) == "사진 5장 · 이날의 기록을 적어 보세요")
    }
}
