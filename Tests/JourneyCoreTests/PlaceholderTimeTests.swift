#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Testing
@testable import JourneyCore

/// Capture times a tool wrote one second apart onto photos saved together. Synthetic records only.
struct PlaceholderTimeDetectionTests {
    let source = UUID()
    func photo(_ wall: String?, camera: String? = nil, gpsUTC: String? = nil, located: Bool = false, source: UUID? = nil,
        name: String = "0.jpg") -> PhotoRecord {
        var metadata = PhotoMetadata(capturedAt: wall, timezoneOffset: nil, camera: camera, lens: nil, width: 1440, height: 1080,
            orientation: 1, latitude: located ? -33.9 : nil, longitude: located ? 18.4 : nil)
        metadata.gpsTimestamp = gpsUTC
        return PhotoRecord(id: UUID(), sourceID: source ?? self.source, relativePath: name,
            fingerprint: FileFingerprint(bytes: 1, modified: Date(timeIntervalSince1970: 1_800_000_000)), metadata: metadata,
            previewIssue: nil, contentDigest: nil)
    }
    func stamp(_ second: Int, minute: Int = 0) -> String { String(format: "2026:04:13 14:%02d:%02d", minute + second / 60, second % 60) }
    /// The traveller's own photos, minutes apart, with a GPS clock an hour behind the wall clock.
    func own(_ count: Int, camera: String = "Phone A") -> [PhotoRecord] {
        (0..<count).map { (n: Int) -> PhotoRecord in
            let day: Int = 2 + n % 10, minute: Int = n % 60
            let taken: String = String(format: "2026:04:%02d 10:%02d:07", day, minute)
            let gps: String = String(format: "2026:04:%02d 09:%02d:05", day, minute)
            return photo(taken, camera: camera, gpsUTC: gps, located: true)
        }
    }

    @Test func aRunOfOneSecondStepsIsFoundWithoutAnyFileName() {
        let received = (0..<12).map { photo(stamp($0), camera: $0 % 3 == 0 ? "Filter Camera" : nil) }
        let photos = own(40) + received
        let runs = PlaceholderTimeDetector.runs(in: photos.shuffled())
        #expect(runs.count == 1 && runs.first?.photoIDs == received.map(\.id))
        #expect(PlaceholderTimeDetector.photoIDs(in: photos) == Set(received.map(\.id)))
    }

    @Test func fourInARowOrABrokenStepIsNotARun() {
        let four = (0..<4).map { photo(stamp($0)) }
        #expect(PlaceholderTimeDetector.runs(in: own(20) + four).isEmpty)
        // Two seconds between the third and the fourth: 3 + 4.
        let broken = [0, 1, 2, 4, 5, 6, 7].map { photo(stamp($0)) }
        #expect(PlaceholderTimeDetector.runs(in: broken).isEmpty)
        // Two photos in one second are a burst, not a stamp: the run ends there.
        let burst = [0, 1, 2, 3, 3, 4, 5, 6].map { photo(stamp($0)) }
        #expect(PlaceholderTimeDetector.runs(in: burst).isEmpty)
        // Photos of two sources are never one run.
        let other = UUID()
        let split = (0..<8).map { photo(stamp($0), source: $0 < 4 ? source : other) }
        #expect(PlaceholderTimeDetector.runs(in: split).isEmpty)
    }

    @Test func theTravellersOwnOneSecondSequenceKeepsItsTimes() {
        // An interval shot by the camera that took most of the trip.
        let sequence = (0..<30).map { photo(stamp($0), camera: "Phone A") }
        #expect(PlaceholderTimeDetector.runs(in: own(60) + sequence).isEmpty)
        // And a sequence whose times agree with the GPS clock, whatever the camera.
        let clocked = (0..<8).map { photo(stamp($0), camera: "Phone B", gpsUTC: String(format: "2026:04:13 13:00:%02d", $0), located: true) }
        #expect(PlaceholderTimeDetector.runs(in: clocked).isEmpty)
    }

    @Test func aSequenceTheGPSClockFollowsKeepsItsTimesWhateverTheCameraClockSays() {
        // An action camera four minutes fast, one frame a second; more frames than it took otherwise.
        func frame(_ n: Int) -> PhotoRecord {
            photo(stamp(n), camera: "Action Cam", gpsUTC: String(format: "2026:04:13 12:%02d:%02d", 56 + n / 60, n % 60), located: true)
        }
        let lapse = (0..<40).map(frame)
        #expect(!PlaceholderTimeDetector.gpsClockAgrees(lapse[0].metadata))
        #expect(PlaceholderTimeDetector.runs(in: own(20) + lapse).isEmpty)
        // A dropped frame leaves two sequences, both real.
        #expect(PlaceholderTimeDetector.runs(in: own(20) + lapse.filter { $0.id != lapse[17].id }).isEmpty)
        // Stamped photos that kept the GPS clocks of the moments they were taken: those do not follow the stamp.
        let stamped = (0..<8).map { photo(stamp(100 + $0), gpsUTC: String(format: "2026:04:1%d 09:%02d:11", 1 + $0 % 2, $0 * 7), located: true) }
        #expect(PlaceholderTimeDetector.photoIDs(in: own(20) + lapse + stamped) == Set(stamped.map(\.id)))
        // Stamped photos standing right after a real sequence are still found.
        let after = (40..<46).map { photo(stamp($0)) }
        #expect(PlaceholderTimeDetector.photoIDs(in: own(20) + lapse + after) == Set(after.map(\.id)))
    }

    @Test func aKnownCamerasPhotoStampedWithTheOthersIsFlaggedToo() {
        // A second person's phone: fourteen photos with their own times, and one in the middle of the run
        // whose GPS clock says two days earlier.
        let otherPhone = (0..<14).map { photo(String(format: "2026:04:11 11:%02d:30", $0), camera: "Phone C",
            gpsUTC: String(format: "2026:04:11 10:%02d:28", $0), located: true) }
        var run = (0..<10).map { photo(stamp($0)) }
        let stray = photo(stamp(10), camera: "Phone C", gpsUTC: "2026:04:11 10:02:05", located: true)
        run.append(stray)
        run += (11..<20).map { photo(stamp($0)) }
        #expect(!PlaceholderTimeDetector.gpsClockAgrees(stray.metadata) && PlaceholderTimeDetector.gpsClockAgrees(otherPhone[0].metadata))
        let flagged = PlaceholderTimeDetector.photoIDs(in: own(40) + otherPhone + run)
        #expect(flagged == Set(run.map(\.id)) && flagged.contains(stray.id))
    }

    @Test func aCameraSeenOnlyInsideTheRunVouchesForNothing() {
        let filtered = (0..<6).map { photo(stamp($0), camera: "Filter Camera") }
        #expect(PlaceholderTimeDetector.photoIDs(in: own(30) + filtered) == Set(filtered.map(\.id)))
    }
}

/// On a synthetic library: placeholder times are set aside without touching the photo, and the trip
/// carries on without them.
struct PlaceholderTimeQuarantineTests {
    // 2026-06-14 00:00 +09:00.
    let tripStart = Date(timeIntervalSince1970: 1_781_362_800)
    func kst(_ hours: Double) -> Date { tripStart.addingTimeInterval(hours * 3600) }

    /// Eight own photos over two days, and six received ones stamped 14:00:00–14:00:05 on the second
    /// day; the fourth of them kept a position far from every own photo.
    func library(_ f: ArchiveFixture) async throws -> (session: LibrarySession, trip: UUID, own: [UUID], received: [UUID], stray: UUID) {
        for (n, stamp) in ["14 09", "14 12", "14 15", "14 18", "15 09", "15 11", "15 12", "15 13"].enumerated() {
            try SharedPhotoLibraryTests.writePhoto(f.source.appendingPathComponent("own-\(n).jpg"), seed: n + 1, width: 1200, height: 800,
                quality: 0.9, wallTime: "2026:06:\(stamp):00:00")
        }
        for n in 0..<6 {
            try SharedPhotoLibraryTests.writePhoto(f.source.appendingPathComponent("\(20_000 + n).jpg"), seed: n == 3 ? 400 : 20 + n,
                width: 1440, height: 1080, quality: 0.8, wallTime: "2026:06:15 14:00:0\(n)", camera: false, gps: n == 3)
        }
        let session = try LibrarySession.create(at: f.library, title: "Placeholder times")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos.sorted { $0.filename < $1.filename }
        let trip = try await session.saveTrip(title: "Trip", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let received = photos.filter { $0.filename.hasPrefix("2000") }.map(\.id)
        return (session, trip.trip.id, photos.filter { $0.filename.hasPrefix("own") }.map(\.id), received, received[3])
    }

    @Test func placeholderTimesLeaveTheDaysTheRouteAndTheReferences() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, trip, own, received, stray) = try await library(f)
        // As recorded, the six sit on the last day and the located one ends the route far away.
        let before = try await session.analyzeTrip(tripID: trip, photoEvidence: .exifGPSAndCorrections)
        #expect(before.photos.filter { received.contains($0.id) }.allSatisfy { $0.time.map { $0 >= kst(38) } == true })
        #expect(try #require((before.movements.map(\.end) + before.visits.map(\.end)).max()) > kst(37.5))
        let recorded = try await session.snapshot().photos

        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 6)
        let workspace = try await session.tripWorkspace(tripID: trip)
        #expect(workspace.photos.filter { received.contains($0.id) }.allSatisfy { $0.time == nil })
        #expect(workspace.photos.filter { own.contains($0.id) }.allSatisfy { $0.time != nil })
        // Nothing of the photo or its recorded metadata changed: only a clock revision was appended.
        let snapshot = try await session.snapshot()
        #expect(snapshot.photos == recorded)
        #expect(snapshot.temporal.clockRevision(for: stray)?.parameters?.setsRecordedTimeAside == true)
        #expect(try CameraClock.resolve(try #require(recorded.first { $0.id == stray }).metadata,
            parameters: snapshot.temporal.clockParameters(for: stray)).original == kst(38).addingTimeInterval(3))
        // On no day, and no reference another photo's clock can be set by.
        let display = PhotoCaptureDisplayIndex(photos: snapshot.photos, clockRevisions: snapshot.temporal.clockRevisions)
        #expect(received.allSatisfy { display.value(for: $0)?.dayKey == nil && display.value(for: $0)?.basis == .unknown })
        let references = try PhotoClockReferenceIndex(photos: snapshot.photos, clockRevisions: snapshot.temporal.clockRevisions,
            excludingPhotoID: UUID(), timeZoneID: "Asia/Seoul")
        #expect(references.photoIDs == Set(own))
        // The route ends with the traveller's own last photo.
        let after = try await session.analyzeTrip(tripID: trip, photoEvidence: .exifGPSAndCorrections)
        #expect(after.photos.first { $0.id == stray }?.time == nil)
        #expect(try #require((after.movements.map(\.end) + after.visits.map(\.end)).max()) <= kst(37))
        // The same pass again, alone or before the zones are settled, writes nothing.
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 0)
        _ = try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: trip)
        #expect(try await session.tripWorkspace(tripID: trip).photos.filter { received.contains($0.id) }.allSatisfy { $0.time == nil })
    }

    @Test func aTimeTheOwnerSetsTakesThePhotoOutAndStaysOut() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, trip, _, received, _) = try await library(f)
        _ = try await session.setAsidePlaceholderTimes(tripID: trip)
        _ = try await session.correctClock(photoIDs: [received[0]],
            parameters: ClockParameters(timeZoneID: "Asia/Seoul", reportedCaptureTime: kst(10)), reason: "직접 확인")
        #expect(try await session.tripWorkspace(tripID: trip).photos.first { $0.id == received[0] }?.time == kst(10))
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 0)
        #expect(try await session.tripWorkspace(tripID: trip).photos.first { $0.id == received[0] }?.time == kst(10))
    }

    @Test func tripsThatShareStampedPhotosAgreeAboutThem() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, trip, own, received, _) = try await library(f)
        // A second trip holds three of the six: no run of its own.
        let part = try await session.saveTrip(title: "Part", start: kst(24), end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: own.suffix(4) + received.prefix(3), evidenceSourceIDs: []).trip.id
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 6)
        #expect(try await session.setAsidePlaceholderTimes(tripID: part) == 0)
        _ = try await session.assumeTripTimeZoneForUnzonedPhotos(tripID: part)
        #expect(try await session.tripWorkspace(tripID: part).photos.filter { received.contains($0.id) }.allSatisfy { $0.time == nil })
        #expect(try await session.prepareSharedPhotoRecovery(tripID: part).targets.map(\.id).sorted { $0.uuidString < $1.uuidString }
            == received.prefix(3).sorted { $0.uuidString < $1.uuidString })
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 0)
        // Whichever trip is looked at first.
        let g = try ArchiveFixture(); defer { g.clean() }
        let (other, whole, own2, received2, _) = try await library(g)
        let small = try await other.saveTrip(title: "Part", start: kst(24), end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: own2.suffix(4) + received2.prefix(3), evidenceSourceIDs: []).trip.id
        #expect(try await other.setAsidePlaceholderTimes(tripID: small) == 3)
        #expect(try await other.setAsidePlaceholderTimes(tripID: whole) == 3)
        #expect(try await other.setAsidePlaceholderTimes(tripID: small) == 0)
    }

    @Test func aSetAsideTimeCanBeRestoredFromTheHistory() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, trip, _, received, _) = try await library(f)
        _ = try await session.setAsidePlaceholderTimes(tripID: trip)
        let setAside = try #require(try await session.snapshot().temporal.clockRevision(for: received[0]))
        _ = try await session.correctClock(photoIDs: [received[0]],
            parameters: ClockParameters(timeZoneID: "Asia/Seoul", reportedCaptureTime: kst(10)), reason: "직접 확인")
        // The owner goes back to the set-aside entry: the photo is without a time again, and the rule's.
        _ = try await session.correctClock(photoIDs: [received[0]], parameters: setAside.parameters, reason: setAside.reason)
        #expect(try await session.tripWorkspace(tripID: trip).photos.first { $0.id == received[0] }?.time == nil)
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 0)
        #expect(try await session.prepareSharedPhotoRecovery(tripID: trip).targets.contains { $0.id == received[0] })
    }

    @Test func aPhotoNoLongerInARunGetsItsRecordedTimeBack() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let (session, trip, own, received, _) = try await library(f)
        _ = try await session.setAsidePlaceholderTimes(tripID: trip)
        // The trip keeps only three of the six: three in a row are not a run.
        _ = try await session.saveTrip(id: trip, title: "Trip", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: own + received.prefix(3), evidenceSourceIDs: [])
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 3)
        let photos = try await session.tripWorkspace(tripID: trip).photos
        #expect(photos.filter { received.contains($0.id) }.map(\.time) == [0, 1, 2].map { kst(38).addingTimeInterval($0) })
    }
}

/// Placing a photo that lost its time over the whole trip: by the position and GPS clock it kept, or
/// by the one stay every photo it resembles belongs to. Synthetic vectors and positions.
struct PlaceholderTimeRecoveryTests {
    let base = SharedPhotoRecoveryTests()
    func hour(_ h: Double) -> Date { base.hour(h) }
    func target(fix: SharedPhotoRecovery.Fix? = nil) -> SharedPhotoRecovery.Target {
        .init(id: UUID(), detection: SharedPhotoDetection(reasons: [.placeholderTime, .noCamera], channel: nil, latestCapture: hour(10_000),
            boundBasis: .fileDate, sequence: nil, needsTime: true, needsPlace: fix == nil), fix: fix)
    }
    func recover(_ target: SharedPhotoRecovery.Target, _ references: [SharedPhotoRecovery.Reference], _ vectors: [UUID: [Float]],
        light: [UUID: SharedPhotoRecovery.Light] = [:]) -> SharedPhotoRecovery.Estimate? {
        SharedPhotoRecovery.recover(targets: [target], vectors: vectors, references: references, trip: base.trip) { light[$0] }.estimates[target.id]
    }

    @Test func aGPSClockThatFitsTheTripIsTheMoment() throws {
        let (references, vectors) = base.library()
        // Taken beside the traveller's 20:00 photo of day one, twenty minutes later; no visual feature needed.
        let there = target(fix: .init(coordinate: base.place(5), gpsTime: hour(20.33)))
        let estimate = try #require(recover(there, references, vectors))
        #expect(estimate.rule == .gpsTime && estimate.time == hour(20.33) && estimate.coordinate == base.place(5))
        #expect(estimate.witnessPhotoIDs == [references[5].id, references[6].id])
        // A GPS clock that would put the traveller a continent away from the photos around it is not believed.
        let far = target(fix: .init(coordinate: try GeoCoordinate(latitude: 5, longitude: 100), gpsTime: hour(60)))
        #expect(recover(far, references, vectors) == nil)
        // Nor one outside the trip.
        #expect(recover(target(fix: .init(coordinate: base.place(5), gpsTime: hour(-30))), references, vectors)?.rule != .gpsTime)
    }

    @Test func aPositionWithoutAClockTakesTheHoursTheTravellerWasThere() throws {
        var (references, vectors) = base.library()
        let spot = target(fix: .init(coordinate: base.place(3), gpsTime: nil))
        let estimate = try #require(recover(spot, references, vectors))
        #expect(estimate.rule == .ownPlace && estimate.time == hour(12) && estimate.coordinate == base.place(3))
        #expect(!SharedPhotoRecovery.joins(estimate))
        // Back at the same spot two days later: the position no longer says which day.
        let again = UUID()
        references.append(.init(id: again, time: hour(61), coordinate: base.place(3)))
        vectors[again] = base.unit(900)
        #expect(recover(spot, references, vectors) == nil)
    }

    @Test func photosOfOneStayGiveAnIntervalWithinTheDay() throws {
        var (references, vectors) = base.library()
        // The same room in the morning and in the evening of day two, a kilometre of rounding apart.
        let room = base.unit(2_000)
        let morning = UUID(), evening = UUID()
        references.append(.init(id: morning, time: hour(31), coordinate: base.place(40)))
        references.append(.init(id: evening, time: hour(45), coordinate: base.place(40)))
        vectors[morning] = base.near(room, distance: 0.20, towards: 2_001)
        vectors[evening] = base.near(room, distance: 0.21, towards: 2_002)
        let received = target()
        vectors[received.id] = base.near(room, distance: 0.19, towards: 2_003)
        let estimate = try #require(recover(received, references, vectors))
        #expect(estimate.rule == .sameStay && estimate.earliest == hour(31) && estimate.latest == hour(45))
        #expect(estimate.coordinate == base.place(40) && estimate.confidence <= 0.5)
        #expect(Set(estimate.witnessPhotoIDs) == [morning, evening])
        // The same room again three days on: more than a day apart says nothing.
        let later = UUID()
        references.append(.init(id: later, time: hour(90), coordinate: base.place(41)))
        vectors[later] = base.near(room, distance: 0.20, towards: 2_004)
        #expect(recover(received, references, vectors) == nil)
    }

    @Test func onlyAStampedPhotoIsPlacedByItsStay() throws {
        var (references, vectors) = base.library()
        let room = base.unit(2_000)
        let morning = UUID(), evening = UUID()
        references.append(.init(id: morning, time: hour(31), coordinate: base.place(40)))
        references.append(.init(id: evening, time: hour(45), coordinate: base.place(40)))
        vectors[morning] = base.near(room, distance: 0.20, towards: 2_001)
        vectors[evening] = base.near(room, distance: 0.21, towards: 2_002)
        // A messenger copy without a time: a rival from other hours leaves it unplaced, as it always did.
        let copy = SharedPhotoRecovery.Target(id: UUID(), detection: SharedPhotoDetection(reasons: [.messengerFilename, .noCaptureTime, .noCamera, .noGPS],
            channel: .kakaoTalk, latestCapture: hour(10_000), boundBasis: .filename, sequence: 1, needsTime: true, needsPlace: true))
        vectors[copy.id] = base.near(room, distance: 0.19, towards: 2_003)
        #expect(recover(copy, references, vectors) == nil)
        let stamped = target()
        vectors[stamped.id] = vectors[copy.id]
        #expect(recover(stamped, references, vectors)?.rule == .sameStay)
    }

    @Test func aNightViewIsNotPlacedByTheSamePlaceInDaylight() throws {
        var (references, vectors) = base.library()
        let view = base.unit(3_000)
        let day = UUID(), night = UUID()
        references.append(.init(id: day, time: hour(13), coordinate: base.place(50)))
        references.append(.init(id: night, time: hour(68), coordinate: base.place(50)))
        vectors[day] = base.near(view, distance: 0.20, towards: 3_001)
        vectors[night] = base.near(view, distance: 0.21, towards: 3_002)
        let received = target()
        vectors[received.id] = base.near(view, distance: 0.19, towards: 3_003)
        #expect(recover(received, references, vectors) == nil)
        let estimate = try #require(recover(received, references, vectors, light: [received.id: .dark, day: .bright, night: .dark]))
        #expect(estimate.rule == .sameStay && estimate.time == hour(68) && estimate.witnessPhotoIDs == [night])
        // A look that is neither dark nor bright rules nothing out.
        #expect(recover(received, references, vectors, light: [day: .bright, night: .dark]) == nil)
    }

    @Test func theUpperThirdOfAThumbnailSaysDayOrNight() throws {
        func picture(top: CGFloat, bottom: CGFloat) throws -> CGImage {
            let context = try #require(CGContext(data: nil, width: 120, height: 90, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: bottom, green: bottom, blue: bottom, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
            context.setFillColor(CGColor(red: top, green: top, blue: top, alpha: 1)); context.fill(CGRect(x: 0, y: 60, width: 120, height: 30))
            return try #require(context.makeImage())
        }
        let sky = try #require(SharedPhotoFeatureStore.upperLuminance(try picture(top: 0.9, bottom: 0.1)))
        let night = try #require(SharedPhotoFeatureStore.upperLuminance(try picture(top: 0.05, bottom: 0.8)))
        #expect(SharedPhotoRecovery.Light(upperLuminance: sky) == .bright && SharedPhotoRecovery.Light(upperLuminance: night) == .dark)
        #expect(SharedPhotoRecovery.Light(upperLuminance: 0.4) == nil)
    }
}

extension PlaceholderTimeQuarantineTests {
    @Test(.enabled(if: EngineAvailability.photoFeatures)) func aStampedCopyOfTheTravellersPhotoGoesBackToItsDayAsAnEstimate() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        // A second person sent back the 15:00 photo of day one; it was saved with the others on day two.
        try SharedPhotoLibraryTests.writePhoto(f.source.appendingPathComponent("20006.jpg"), seed: 3, width: 1440, height: 960,
            quality: 0.8, wallTime: "2026:06:15 14:00:06", camera: false, gps: false)
        let (session, trip, own, received, stray) = try await library(f)
        let copy = try #require(received.last)
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 7)
        let plan = try await session.prepareSharedPhotoRecovery(tripID: trip)
        // Every stamped photo is looked for over the whole trip, and none lends its time to another.
        #expect(Set(plan.targets.map(\.id)) == Set(received) && Set(plan.references.map(\.id)) == Set(own))
        #expect(plan.targets.allSatisfy { $0.knownTime == nil && $0.detection.needsTime && $0.detection.reasons.contains(.placeholderTime) })
        #expect(plan.targets.first { $0.id == stray }?.fix != nil && plan.targets.first { $0.id == copy }?.fix == nil)

        let outcome = try await session.recoverSharedPhotos(tripID: trip)
        #expect(outcome.received == 7 && outcome.estimated == 1 && outcome.timesChanged == 1)
        let estimates = try await session.sharedPhotoEstimates(tripID: trip)
        #expect(estimates[copy]?.estimate?.rule == .sameImage && estimates[copy]?.estimate?.time == kst(15))
        #expect(estimates[copy]?.explanation.contains("저장할 때 붙은 시각") == true)
        let snapshot = try await session.snapshot()
        let display = PhotoCaptureDisplayIndex(photos: snapshot.photos, clockRevisions: snapshot.temporal.clockRevisions)
        #expect(display.value(for: copy)?.basis == .inferred && display.value(for: copy)?.dayKey == "2026-06-14")
        // The others stay without a time: nothing placed them.
        let photos = try await session.tripWorkspace(tripID: trip).photos
        #expect(photos.first { $0.id == copy }?.time == kst(15))
        #expect(photos.filter { received.contains($0.id) && $0.id != copy }.allSatisfy { $0.time == nil })
        // Running both rules again changes nothing.
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 0)
        #expect(try await session.recoverSharedPhotos(tripID: trip).timesChanged == 0)
        // Out of every run, the estimated photo gets its recorded time back in the same pass as the others.
        _ = try await session.saveTrip(id: trip, title: "Trip", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: own + received.prefix(2) + [copy], evidenceSourceIDs: [])
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 3)
        _ = try await session.recoverSharedPhotos(tripID: trip)
        #expect(try await session.tripWorkspace(tripID: trip).photos.first { $0.id == copy }?.time == kst(38).addingTimeInterval(6))
        #expect(try await session.sharedPhotoEstimates(tripID: trip)[copy]?.estimate == nil)
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 0)
        _ = try await session.saveTrip(id: trip, title: "Trip", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: own + received, evidenceSourceIDs: [])
        // Back in the run, the three are set aside again (the others were never given back) and the copy is placed again.
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 3)
        #expect(try await session.recoverSharedPhotos(tripID: trip).estimated == 1)
        // The owner rejects the estimate: the photo is without a time again, not back at the stamped one.
        try await session.rejectSharedPhotoEstimate(tripID: trip, photoID: copy)
        #expect(try await session.tripWorkspace(tripID: trip).photos.first { $0.id == copy }?.time == nil)
        #expect(try await session.setAsidePlaceholderTimes(tripID: trip) == 0)
    }
}

/// The local model's part, with a stand-in for the model: no test talks to one.
struct PlaceholderTimeModelTests {
    let base = SharedPhotoRecoveryTests()
    func hour(_ h: Double) -> Date { base.hour(h) }
    /// A ten-day trip whose first four days hold the library's photos.
    var trip: DateInterval { DateInterval(start: base.start, end: base.start.addingTimeInterval(10 * 86_400)) }

    struct Setup {
        var references: [SharedPhotoRecovery.Reference]
        var vectors: [UUID: [Float]]
        let target: SharedPhotoRecovery.Target
        let folder: URL
        func thumbnail(_ id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).jpg") }
    }
    func setup(placeholder: Bool = true, saved: Double = 100_000, extra: [(time: Double, place: Int, distance: Double)] = []) throws -> Setup {
        var (references, vectors) = base.library()
        let target = SharedPhotoRecovery.Target(id: UUID(), detection: SharedPhotoDetection(reasons: placeholder ? [.placeholderTime, .noCamera, .noGPS]
            : [.noCaptureTime, .noCamera, .noGPS], channel: nil, latestCapture: hour(saved), boundBasis: .fileDate, sequence: nil,
            needsTime: true, needsPlace: true))
        // Past "unrelated" for a bounded question, still shown for the whole trip.
        let view = vectors[references[20].id]!
        vectors[target.id] = base.near(view, distance: 0.6, towards: 4_000)
        for (n, item) in extra.enumerated() {
            let id = UUID()
            references.append(.init(id: id, time: hour(item.time), coordinate: base.place(item.place)))
            vectors[id] = base.near(vectors[target.id]!, distance: item.distance, towards: 4_100 + n)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("JourneyAsk-\(UUID())")
        for (n, id) in ([target.id] + references.map(\.id)).enumerated() {
            try SharedPhotoLibraryTests.writePhoto(folder.appendingPathComponent("\(id.uuidString).jpg"), seed: n, width: 64, height: 48,
                quality: 0.8, wallTime: nil)
        }
        return Setup(references: references, vectors: vectors, target: target, folder: folder)
    }
    func ask(_ s: Setup, _ questioner: SharedPhotoQuestioner, readings: inout SharedPhotoReadings) async throws -> SharedPhotoRecovery.Estimate? {
        let matcher = SharedPhotoRecovery.Matcher(references: s.references, vectors: s.vectors, trip: trip)
        var targets = [s.target]
        return try await LibrarySession.askLocalModel(targets: &targets, open: [0], vectors: s.vectors, matcher: matcher, zone: .gmt,
            questioner: questioner, readings: &readings, limit: 24, thumbnail: s.thumbnail, recognize: { _ in [] }).extra[s.target.id]
    }

    @Test func theModelIsBelievedWhenItNamesTheSameStayInEitherOrder() async throws {
        let s = try setup(); defer { try? FileManager.default.removeItem(at: s.folder) }
        let truth = try Data(contentsOf: s.thumbnail(s.references[20].id))
        let questions = SharedPhotoLibraryTests.Counter()
        // A model that recognises the stay itself, wherever it stands among the candidates.
        let sees = SharedPhotoQuestioner(model: "stand-in") { _, candidates in
            await questions.increment()
            return .init(index: candidates.firstIndex(of: truth), confidence: 0.8, model: "stand-in")
        }
        var readings = SharedPhotoReadings()
        let estimate = try #require(try await ask(s, sees, readings: &readings))
        #expect(estimate.rule == .localModel && estimate.time == hour(80) && estimate.confidence <= 0.5)
        #expect(estimate.witnessPhotoIDs == [s.references[20].id])
        #expect(await questions.value == 2)
        // Kept: the same photo and candidates are not asked about again.
        #expect(try await ask(s, sees, readings: &readings) == estimate)
        #expect(await questions.value == 2)
    }

    @Test func aPhotoStampedOnTheLastDayIsStillAskedAboutOverTheWholeTrip() async throws {
        // Saved with the others on the evening of day ten; the stay it shows was on day four.
        let s = try setup(saved: 238); defer { try? FileManager.default.removeItem(at: s.folder) }
        let matcher = SharedPhotoRecovery.Matcher(references: s.references, vectors: s.vectors, trip: trip)
        #expect(matcher.questionWindow(for: s.target) == DateInterval(start: trip.start, end: hour(238)))
        #expect(matcher.placeCandidates(for: s.target, vector: s.vectors[s.target.id]!).first?.representative == s.references[20].id)
        let truth = try Data(contentsOf: s.thumbnail(s.references[20].id))
        let sees = SharedPhotoQuestioner(model: "stand-in") { _, candidates in
            .init(index: candidates.firstIndex(of: truth), confidence: 0.8, model: "stand-in")
        }
        var readings = SharedPhotoReadings()
        #expect(try await ask(s, sees, readings: &readings)?.time == hour(80))
        // A photo that only lost its time keeps the two days before it was sent.
        let plain = try setup(placeholder: false, saved: 238); defer { try? FileManager.default.removeItem(at: plain.folder) }
        #expect(matcher.questionWindow(for: plain.target).duration == 2 * 86_400)
    }

    @Test func anAnswerThatFollowsTheOrderOrIsUnsureIsNotKeptAsAPlace() async throws {
        let s = try setup(); defer { try? FileManager.default.removeItem(at: s.folder) }
        let questions = SharedPhotoLibraryTests.Counter()
        // Always the first image shown: turned around, that is another stay.
        let first = SharedPhotoQuestioner(model: "first") { _, _ in
            await questions.increment()
            return .init(index: 0, confidence: 0.9, model: "first")
        }
        var readings = SharedPhotoReadings()
        #expect(try await ask(s, first, readings: &readings) == nil)
        #expect(try await ask(s, first, readings: &readings) == nil)
        #expect(await questions.value == 2)
        // Not confident: asked once, nothing placed.
        let unsure = SharedPhotoQuestioner(model: "unsure") { _, _ in
            await questions.increment()
            return .init(index: 0, confidence: 0.4, model: "unsure")
        }
        #expect(try await ask(s, unsure, readings: &readings) == nil)
        #expect(await questions.value == 3)
        // A model that is not running: nothing placed, nothing kept, and the run goes on.
        let absent = SharedPhotoQuestioner(model: "absent") { _, _ in nil }
        #expect(try await ask(s, absent, readings: &readings) == nil)
        #expect(readings.answers.count == 2)
    }

    @Test func aPlaceVisitedOnTwoDaysIsNotChosenBetween() async throws {
        // The same spot on day one and day three, both looking like the photo.
        let s = try setup(extra: [(time: 6, place: 60, distance: 0.3), (time: 54, place: 60, distance: 0.32)])
        defer { try? FileManager.default.removeItem(at: s.folder) }
        let truth = try Data(contentsOf: s.thumbnail(s.references[24].id))
        let sees = SharedPhotoQuestioner(model: "stand-in") { _, candidates in
            .init(index: candidates.firstIndex(of: truth), confidence: 0.9, model: "stand-in")
        }
        var readings = SharedPhotoReadings()
        #expect(try await ask(s, sees, readings: &readings) == nil)
        // The model did name it, both times: it is the second visit that leaves the day open.
        #expect(readings.answers.values.map(\.index) == [0])
    }

    @Test func onlyAStampedPhotoIsAskedAboutOverTheWholeTrip() async throws {
        // A photo with no time and no bound, not from a stamped run: ten days are too many to offer.
        let s = try setup(placeholder: false); defer { try? FileManager.default.removeItem(at: s.folder) }
        let questions = SharedPhotoLibraryTests.Counter()
        let any = SharedPhotoQuestioner(model: "stand-in") { _, _ in
            await questions.increment()
            return .init(index: 0, confidence: 0.9, model: "stand-in")
        }
        var readings = SharedPhotoReadings()
        #expect(try await ask(s, any, readings: &readings) == nil)
        #expect(await questions.value == 0)
    }
}
