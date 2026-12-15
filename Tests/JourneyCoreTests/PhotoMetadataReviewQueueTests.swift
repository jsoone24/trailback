import Foundation
import Testing
@testable import JourneyCore

struct PhotoMetadataReviewQueueTests {
    private let start = Date(timeIntervalSince1970: 1_781_395_200)
    private let source = UUID()
    private func label(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.timeZone = .gmt; formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
    private func sample(_ name: String, camera: String = "Phone A", minutes: Double?, gps: GeoCoordinate? = nil,
                        ownerTime: Bool = false, source: UUID? = nil) -> PhotoMetadataReviewQueue.Sample {
        .init(id: UUID(), relativePath: "DCIM/\(name).HEIC", sourceID: source ?? self.source, camera: camera,
              time: minutes.map { start.addingTimeInterval($0 * 60) }, gps: gps, ownerTime: ownerTime)
    }

    @Test func photoOutOfFileOrderIsPutBetweenItsNeighbours() throws {
        var samples = (1...10).map { sample(String(format: "IMG_%04d", $0), minutes: Double($0)) }
        // IMG_0005 says three hours before its neighbours; IMG_0008 has no time at all.
        samples[4] = sample("IMG_0005", minutes: 4 - 180)
        samples[7] = sample("IMG_0008", minutes: nil)
        let items = PhotoMetadataReviewQueue.sequenceItems(samples, timeLabel: label)
        #expect(items.count == 2)
        let early = try #require(items.first { $0.photoID == samples[4].id })
        #expect(early.problem == .timeOutOfOrder && early.summary == "앞 사진보다 3시간 빠릅니다.")
        #expect(early.fix == .setTime(start.addingTimeInterval(5 * 60)) && early.fixTitle == "앞뒤에 맞추기")
        #expect(early.referencePhotoIDs == [samples[3].id, samples[5].id])
        let undated = try #require(items.first { $0.photoID == samples[7].id })
        #expect(undated.summary == "촬영 시각이 기록되지 않았습니다." && undated.fix == .setTime(start.addingTimeInterval(8 * 60)))
    }

    @Test func manyDisagreeingNumbersAreTwoDevicesNotWrongClocks() {
        // Two phones writing the same prefix into one folder: every other number is a day apart.
        let samples = (1...40).map { sample(String(format: "IMG_%04d", $0), minutes: $0.isMultiple(of: 2) ? Double($0) + 1440 : Double($0)) }
        #expect(PhotoMetadataReviewQueue.sequenceItems(samples, timeLabel: label).isEmpty)
    }

    @Test func ownerTimedPhotosAndOtherCamerasAreNotSecondGuessed() {
        var samples = (1...10).map { sample(String(format: "IMG_%04d", $0), minutes: Double($0)) }
        samples[4] = sample("IMG_0005", minutes: -300, ownerTime: true)
        samples.append(sample("IMG_0006", camera: "Camera C", minutes: 900))
        #expect(PhotoMetadataReviewQueue.sequenceItems(samples, timeLabel: label).isEmpty)
    }

    @Test func cameraLeftOnAnotherTimeZoneIsFoundByWhereTheOtherCameraWas() throws {
        // The phone walks east 1 km every 10 minutes; the second camera saw the same places with its
        // clock nine hours ahead.
        func place(_ step: Int) throws -> GeoCoordinate { try GeoCoordinate(latitude: 10.0, longitude: 20.0 + Double(step) * 0.00916) }
        var samples = try (0..<30).map { try sample(String(format: "IMG_%04d", $0), minutes: Double($0 * 10), gps: place($0)) }
        let camera = try (0..<12).map { try sample(String(format: "CAM_%04d", $0), camera: "Camera B", minutes: Double($0 * 20) + 540, gps: place($0 * 2)) }
        samples += camera
        let items = PhotoMetadataReviewQueue.cameraItems(samples)
        let item = try #require(items.first)
        #expect(items.count == 1 && item.problem == .cameraClock)
        #expect(item.summary == "Camera B 카메라의 시계가 9시간 빠릅니다.")
        guard case .shiftClock(let seconds, let ids) = item.fix else { Issue.record("no shift"); return }
        #expect(seconds == -9 * 3600 && Set(ids) == Set(camera.map(\.id)))
        #expect(item.fixTitle == "12장 모두 9시간 앞당기기")
    }

    @Test func cameraAtTheSamePlaceAllDayIsNotShifted() throws {
        let base = try GeoCoordinate(latitude: 10.0, longitude: 20.0)
        let samples = (0..<20).map { sample(String(format: "IMG_%04d", $0), minutes: Double($0 * 30), gps: base) } +
            (0..<10).map { sample(String(format: "CAM_%04d", $0), camera: "Camera B", minutes: Double($0 * 60), gps: base) }
        #expect(PhotoMetadataReviewQueue.cameraItems(samples).isEmpty)
    }

    /// Five irregular sightseeing stops a day for three days, in minutes from the first midnight.
    private var stops: [Double] {
        (0..<3).flatMap { day in [550.0, 707, 785, 998, 1192].map { $0 + Double(day * 1440 + day * 7) } }
    }

    @Test func cameraWithoutGPSLeftOnHomeTimeIsFoundByWhenThePhoneTookPhotos() throws {
        let gps = try GeoCoordinate(latitude: 10.0, longitude: 20.0)
        let phone = stops.enumerated().flatMap { stop, start in
            (0..<6).map { sample(String(format: "IMG_%04d", stop * 6 + $0), minutes: start + Double($0 * 2), gps: gps) }
        }
        // The compact camera has no GPS and its clock is nine hours ahead.
        let camera = stops.enumerated().flatMap { stop, start in
            [1.0, 3, 5].enumerated().map { sample(String(format: "CAM_%04d", stop * 3 + $0.offset), camera: "Camera B", minutes: start + $0.element + 540) }
        }
        let items = PhotoMetadataReviewQueue.cameraItems(phone + camera)
        let item = try #require(items.first)
        #expect(items.count == 1 && item.summary == "Camera B 카메라의 시계가 9시간 빠릅니다.")
        guard case .shiftClock(let seconds, let ids) = item.fix else { Issue.record("no shift"); return }
        #expect(seconds == -9 * 3600 && Set(ids) == Set(camera.map(\.id)))
        #expect(item.fixReason == "사진 45장 가운데 45장이 9시간 앞당기면 Phone A로 찍은 사진과 5분 안쪽으로 겹칩니다. 지금 시각으로는 0장만 겹칩니다.")
    }

    @Test func cameraWithoutGPSOnTheRightTimeIsLeftAlone() throws {
        let gps = try GeoCoordinate(latitude: 10.0, longitude: 20.0)
        let phone = stops.enumerated().flatMap { stop, start in
            (0..<6).map { sample(String(format: "IMG_%04d", stop * 6 + $0), minutes: start + Double($0 * 2), gps: gps) }
        }
        let camera = stops.enumerated().flatMap { stop, start in
            [1.0, 3, 5].enumerated().map { sample(String(format: "CAM_%04d", stop * 3 + $0.offset), camera: "Camera B", minutes: start + $0.element) }
        }
        #expect(PhotoMetadataReviewQueue.cameraItems(phone + camera).isEmpty)
        // Shooting all day long fits any shift and proves nothing.
        let allDay = (0..<72).map { sample(String(format: "IMG_%04d", $0), minutes: Double(480 + $0 * 10), gps: gps) }
        let steady = (0..<36).map { sample(String(format: "CAM_%04d", $0), camera: "Camera B", minutes: Double(480 + $0 * 20) + 60) }
        #expect(PhotoMetadataReviewQueue.cameraItems(allDay + steady).isEmpty)
    }

    @Test func clockSettingsAreSavedTogetherEvenWithTheSameSetTime() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        _ = try fixture.photo("CAM_0005.JPG"); _ = try fixture.photo("CAM_0006.JPG")
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic clock batch")
        _ = try await library.reference(folder: fixture.source)
        let photos = try await library.snapshot().photos
        #expect(photos.count == 2)
        // A RAW and its JPEG, or two frames between the same neighbours, get the same time.
        let time = start.addingTimeInterval(3600)
        let same = ClockParameters(timeZoneID: "UTC", reportedCaptureTime: time)
        let settings = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, Optional(same)) })
        try await library.correctClocks(settings, reason: "Synthetic same time")
        var temporal = try await library.snapshot().temporal
        #expect(photos.allSatisfy { temporal.clockParameters(for: $0.id)?.reportedCaptureTime == time })
        // All or nothing: one unknown photo saves none of the batch.
        var broken = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, Optional<ClockParameters>.none) })
        broken[UUID()] = .some(nil)
        await #expect(throws: (any Error).self) { try await library.correctClocks(broken, reason: "Synthetic undo") }
        temporal = try await library.snapshot().temporal
        #expect(temporal.clockRevisions.count == 2)
        // Undo puts both back to the camera's own time in one step.
        try await library.correctClocks(Dictionary(uniqueKeysWithValues: photos.map { ($0.id, Optional<ClockParameters>.none) }), reason: "Synthetic undo")
        temporal = try await library.snapshot().temporal
        #expect(photos.allSatisfy { temporal.clockParameters(for: $0.id) == nil } && temporal.clockRevisions.count == 4)
    }

    @Test func strangeLocationSaysHowFarInHowLongAndWhereItBelongs() throws {
        let ardenvale = try GeoCoordinate(latitude: 10.0, longitude: 20.0)
        let harrow = try GeoCoordinate(latitude: 19.94, longitude: 20.0)
        func reference(_ minutes: Double, _ point: GeoCoordinate) -> PhotoMetadataSuggestion.Reference {
            .init(photoID: UUID(), recordSHA256: "", clockRevisionID: nil, locationRevisionID: nil,
                  time: start.addingTimeInterval(minutes * 60), coordinate: point, placeName: nil)
        }
        let target = reference(15, harrow)
        let suggestion = PhotoMetadataSuggestion(id: "s", tripID: UUID(), tripRevisionID: UUID(), target: target,
            references: [reference(0, ardenvale), reference(40, ardenvale)], issue: .suspectLocation, proposedCoordinate: ardenvale,
            radiusMeters: 250, earliestReferenceTime: nil, latestReferenceTime: nil, similarityResultID: nil, reasons: [],
            method: PhotoMetadataSuggestion.impossibleExcursionMethod)
        let item = try #require(PhotoMetadataReviewQueue.locationItem(suggestion, placed: [], accuracy: { _ in nil }, timeLabel: label))
        #expect(item.problem == .strangeLocation && item.summary == "15분 만에 1105 km를 이동한 위치입니다.")
        #expect(item.fix == .moveLocation(ardenvale, radiusMeters: 250) && item.fixTitle == "추정 위치로 옮기기")
        #expect(item.fixReason == "앞 사진(00:00)과 뒤 사진(00:40) 위치로 추정했습니다. 반경 약 250 m 안입니다.")
        // A photo with no place that the map already places by its neighbours needs no decision.
        let missing = PhotoMetadataSuggestion(id: "m", tripID: UUID(), tripRevisionID: UUID(), target: reference(15, ardenvale),
            references: [], issue: .missingLocation, proposedCoordinate: nil, radiusMeters: nil, earliestReferenceTime: nil,
            latestReferenceTime: nil, similarityResultID: nil, reasons: [], method: "")
        #expect(PhotoMetadataReviewQueue.locationItem(missing, placed: [missing.target.photoID], accuracy: { _ in nil }, timeLabel: label) == nil)
        #expect(PhotoMetadataReviewQueue.locationItem(missing, placed: [], accuracy: { _ in nil }, timeLabel: label)?.fix == nil)
    }

    @Test func shiftingAClockKeepsItsZoneOrWritesTheMovedTime() throws {
        let zoned = try #require(TestPhotoMetadata.make(wall: "2026:06:14 10:00:00", offset: "+02:00"))
        let time = try #require(try CameraClock.resolve(zoned).corrected)
        let shifted = PhotoMetadataReviewQueue.shiftedParameters(zoned, current: nil, time: time, by: -3600, zoneID: "UTC")
        #expect(shifted.offsetSeconds == -3600 && shifted.reportedCaptureTime == nil)
        #expect(try CameraClock.resolve(zoned, parameters: shifted).corrected == time.addingTimeInterval(-3600))
        let unzoned = try #require(TestPhotoMetadata.make(wall: "2026:06:14 10:00:00", offset: nil))
        let written = PhotoMetadataReviewQueue.shiftedParameters(unzoned, current: nil, time: time, by: 600, zoneID: "Etc/GMT-2")
        #expect(written.reportedCaptureTime == time.addingTimeInterval(600) && written.timeZoneID == "Etc/GMT-2")
    }

    @Test func wordsReadNaturally() {
        #expect(PhotoMetadataReviewQueue.duration(40) == "40초")
        #expect(PhotoMetadataReviewQueue.duration(15 * 60) == "15분")
        #expect(PhotoMetadataReviewQueue.duration(3 * 3600 + 20 * 60) == "3시간 20분")
        #expect(PhotoMetadataReviewQueue.duration(26 * 3600) == "1일 2시간")
        #expect(PhotoMetadataReviewQueue.distance(350) == "350 m")
        #expect(PhotoMetadataReviewQueue.distance(1_240) == "1.2 km")
        #expect(PhotoMetadataReviewQueue.distance(900_400) == "900 km")
    }

    @Test func keepingAsIsIsRememberedAndCanBeUndone() async throws {
        let fixture = try ArchiveFixture(); defer { fixture.clean() }
        let library = try LibrarySession.create(at: fixture.library, title: "Synthetic keep")
        let trip = UUID()
        try await library.keepPhotoMetadataAsIs(tripID: trip, keys: ["time:a", "camera:b"], kept: true)
        #expect(try await library.keptPhotoMetadataReviewKeys(tripID: trip) == ["time:a", "camera:b"])
        #expect(try await library.keptPhotoMetadataReviewKeys(tripID: UUID()).isEmpty)
        try await library.keepPhotoMetadataAsIs(tripID: trip, keys: ["time:a"], kept: false)
        let reopened = try LibrarySession.open(at: fixture.library)
        #expect(try await reopened.keptPhotoMetadataReviewKeys(tripID: trip) == ["camera:b"])
    }
}

private enum TestPhotoMetadata {
    static func make(wall: String, offset: String?) -> PhotoMetadata? {
        PhotoMetadata(capturedAt: wall, timezoneOffset: offset, camera: "Camera C", lens: nil, width: 1, height: 1,
                      orientation: 1, latitude: nil, longitude: nil)
    }
}
