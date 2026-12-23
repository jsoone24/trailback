#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif
@testable import JourneyCore

/// Photos received from someone else after a trip: no capture time (or the moment they were sent),
/// no camera, no position. All fixtures are synthetic.
struct SharedPhotoDetectionTests {
    let seoul = TimeZone(identifier: "Asia/Seoul")!
    func metadata(captured: String? = nil, camera: String? = nil, width: Int = 4032, height: Int = 3024,
        latitude: Double? = nil, longitude: Double? = nil) -> PhotoMetadata {
        PhotoMetadata(capturedAt: captured, timezoneOffset: nil, camera: camera, lens: nil, width: width, height: height,
            orientation: 1, latitude: latitude, longitude: longitude)
    }
    func instant(_ text: String, _ zone: TimeZone) -> Date {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = zone; formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.date(from: text)!
    }

    @Test func messengerNamesGiveTheMomentTheyWereSavedAndTheOrderInABatch() throws {
        let kakao = try #require(SharedPhotoDetector.readName("KakaoTalk_20250415_153012345.jpg", zones: [seoul]))
        #expect(kakao.channel == .kakaoTalk && kakao.latest == instant("2025-04-15 15:30:12", seoul))
        let next = try #require(SharedPhotoDetector.readName("KakaoTalk_20250415_153012678.jpg", zones: [seoul]))
        #expect(try #require(next.sequence) > #require(kakao.sequence))
        // A date only: the photo was taken that day or earlier, so the bound is the end of the day.
        let whatsApp = try #require(SharedPhotoDetector.readName("IMG-20250415-WA0007.jpg", zones: [seoul]))
        #expect(whatsApp.channel == .whatsApp && whatsApp.latest == instant("2025-04-15 23:59:59", seoul))
        let image = try #require(SharedPhotoDetector.readName("WhatsApp Image 2025-04-15 at 3.30.12 PM.jpeg", zones: [seoul]))
        #expect(image.latest == instant("2025-04-15 15:30:12", seoul))
        #expect(SharedPhotoDetector.readName("photo_2025-04-15_15-30-12.jpg", zones: [seoul])?.channel == .telegram)
        #expect(SharedPhotoDetector.readName("FB_IMG_1744698800000.jpg", zones: [seoul])?.latest == Date(timeIntervalSince1970: 1_744_698_800))
        // Read in either zone the receiving phone might have used, the later reading is the bound.
        let both = try #require(SharedPhotoDetector.readName("KakaoTalk_20250415_153012345.jpg", zones: [seoul, .gmt]))
        #expect(both.latest == instant("2025-04-15 15:30:12", .gmt))
        #expect(SharedPhotoDetector.readName("IMG_0001.JPG", zones: [seoul]) == nil)
        #expect(!SharedPhotoDetector.mayBeMessengerName("IMG_0001.JPG") && SharedPhotoDetector.mayBeMessengerName("KakaoTalk_x.jpg"))
    }

    @Test func aCameraOriginalIsNotReceived() {
        let original = metadata(captured: "2025:04:15 10:00:00", camera: "Phone", latitude: 10.0, longitude: 20.0)
        #expect(SharedPhotoDetector.detect(filename: "IMG_0001.HEIC", metadata: original, fileModified: Date(), zones: [seoul]) == nil)
        // Without GPS it is still the traveller's own photo: the camera and a capture time are there.
        let plain = metadata(captured: "2025:04:15 10:00:00", camera: "Phone")
        #expect(SharedPhotoDetector.detect(filename: "IMG_0002.HEIC", metadata: plain, fileModified: Date(), zones: [seoul]) == nil)
    }

    @Test func aMessengerCopyLostItsTimeCameraAndPlace() throws {
        let copy = metadata(width: 1280, height: 960)
        let modified = instant("2025-04-21 09:00:00", seoul)
        let detection = try #require(SharedPhotoDetector.detect(filename: "KakaoTalk_20250415_153012345.jpg", metadata: copy,
            fileModified: modified, zones: [seoul]))
        #expect(Set(detection.reasons) == [.messengerFilename, .noCaptureTime, .noCamera, .messengerSize, .noGPS])
        #expect(detection.needsTime && detection.needsPlace && detection.channel == .kakaoTalk)
        // The earlier of the name and the file date bounds the capture time.
        #expect(detection.latestCapture == instant("2025-04-15 15:30:12", seoul) && detection.boundBasis == .filename)
        #expect(detection.summary.hasPrefix("카카오톡으로 받은 사진"))
    }

    @Test func aRecordedTimeEqualToTheTransferIsNotTheCaptureTime() throws {
        // Some messengers stamp the moment of saving into the copy: the same moment as in its name.
        let saved = instant("2025-04-16 21:04:30", seoul)
        let copy = metadata(captured: "2025:04:16 21:04:00", width: 1600, height: 1200)
        let detection = try #require(SharedPhotoDetector.detect(filename: "KakaoTalk_20250416_210430000.jpg", metadata: copy,
            fileModified: saved.addingTimeInterval(3600), zones: [seoul]))
        #expect(detection.reasons.contains(.captureTimeIsTransferTime) && detection.needsTime)
        #expect(try #require(detection.latestCapture) <= saved)
    }

    @Test func anOriginalWithoutCameraInformationKeepsItsTime() throws {
        // An in-app camera, a panorama or an export: no camera, and the file date is the capture moment.
        let taken = instant("2025-04-15 10:00:00", seoul)
        let own = metadata(captured: "2025:04:15 10:00:00")
        #expect(SharedPhotoDetector.detect(filename: "IMG_0001.JPG", metadata: own, fileModified: taken, zones: [seoul]) == nil)
        #expect(SharedPhotoDetector.detect(filename: "IMG_0002.JPG", metadata: metadata(captured: "2025:04:15 10:00:00", width: 2048, height: 1536),
            fileModified: taken, zones: [seoul]).map(\.needsTime) != true)
        // A shared-album copy that still has its time: only its place is looked for.
        let album = try #require(SharedPhotoDetector.detect(filename: "IMG_0003.JPG", metadata: metadata(captured: "2025:04:15 10:00:00",
            width: 2048, height: 1536), fileModified: taken.addingTimeInterval(86_400), zones: [seoul]))
        #expect(!album.needsTime && album.needsPlace && album.sequence == nil)
    }

    @Test func aScreenshotIsNeverAReceivedPhoto() {
        let screen = metadata(width: 1170, height: 2532)
        #expect(SharedPhotoDetector.detect(filename: "Screenshot 2025-04-15 at 10.00.00.png", metadata: screen, fileModified: Date(), zones: [seoul]) == nil)
        #expect(SharedPhotoDetector.detect(filename: "Screenshot_20250415-100000.jpg", metadata: screen, fileModified: Date(), zones: [seoul]) == nil)
        #expect(SharedPhotoDetector.detect(filename: "IMG_0042.PNG", metadata: metadata(width: 2048, height: 1536), fileModified: Date(), zones: [seoul]) == nil)
    }

    @Test func anOriginalSentAsAFileKeepsItsTimeAndPlace() throws {
        let file = metadata(captured: "2025:04:15 10:00:00", camera: "Pixel 8", latitude: 10.0, longitude: 20.0)
        let detection = try #require(SharedPhotoDetector.detect(filename: "KakaoTalk_20250415_153012345.jpg", metadata: file,
            fileModified: Date(), zones: [seoul]))
        #expect(!detection.needsTime && !detection.needsPlace)
    }
}

struct SharedPhotoRecoveryTests {
    let start = Date(timeIntervalSince1970: 1_744_675_200)   // 2025-04-15 00:00 UTC
    var trip: DateInterval { DateInterval(start: start, end: start.addingTimeInterval(4 * 86_400)) }
    func hour(_ h: Double) -> Date { start.addingTimeInterval(h * 3600) }
    func place(_ k: Int) -> GeoCoordinate { try! GeoCoordinate(latitude: 10 + Double(k) * 0.01, longitude: 20) }

    /// A deterministic unit vector: basis-like, so different photos are about √2 apart.
    func unit(_ seed: Int, dimension: Int = 32) -> [Float] {
        var state = UInt64(seed &* 2_654_435_761 &+ 97)
        var vector = (0..<dimension).map { _ -> Float in
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(Int64(bitPattern: state >> 1) % 2001 - 1000) / 1000
        }
        let norm = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        vector = vector.map { $0 / norm }
        return vector
    }
    /// A unit vector exactly `distance` away from `vector`, turned towards `towards`.
    func near(_ vector: [Float], distance: Double, towards seed: Int) -> [Float] {
        var other = unit(seed, dimension: vector.count)
        let dot = zip(vector, other).reduce(0) { $0 + $1.0 * $1.1 }
        other = zip(other, vector).map { $0 - dot * $1 }
        let norm = other.reduce(0) { $0 + $1 * $1 }.squareRoot()
        other = other.map { $0 / norm }
        let angle = 2 * asin(distance / 2)
        return zip(vector, other).map { Float(cos(angle)) * $0 + Float(sin(angle)) * $1 }
    }
    func received(_ id: UUID = UUID(), sent: Date?, sequence: Double? = nil, channel: SharedPhotoDetection.Channel? = .kakaoTalk,
        knownTime: Date? = nil) -> SharedPhotoRecovery.Target {
        .init(id: id, detection: SharedPhotoDetection(reasons: [.messengerFilename, .noCaptureTime, .noCamera, .noGPS], channel: channel,
            latestCapture: sent, boundBasis: channel == nil ? .fileDate : .filename,
            sequence: channel == nil ? nil : (sequence ?? sent?.timeIntervalSince1970), needsTime: knownTime == nil, needsPlace: true),
            knownTime: knownTime)
    }

    /// Twenty-four of the traveller's photos over four days, one every four hours, each its own scene.
    func library() -> (references: [SharedPhotoRecovery.Reference], vectors: [UUID: [Float]]) {
        var references: [SharedPhotoRecovery.Reference] = [], vectors: [UUID: [Float]] = [:]
        for k in 0..<24 {
            let id = UUID()
            references.append(.init(id: id, time: hour(Double(k) * 4), coordinate: place(k)))
            vectors[id] = unit(k + 1)
        }
        return (references, vectors)
    }

    @Test func thresholdsAreMeasuredOnTheLibrary() {
        let (references, vectors) = library()
        let matcher = SharedPhotoRecovery.Matcher(references: references, vectors: vectors, trip: trip)
        let thresholds = matcher.thresholds
        #expect(thresholds.unrelated != nil && thresholds.sameImage < thresholds.sameScene)
        #expect(thresholds.sameScene < thresholds.unrelated!)
        // Too few photos to measure: the fixed values.
        let small = SharedPhotoRecovery.Matcher(references: Array(references.prefix(5)), vectors: vectors, trip: trip)
        #expect(small.thresholds == .fallback)
    }

    /// Thresholds measured and photos matched on all cores are those measured and matched one at a
    /// time, and the look of a stay's photos is asked in the same order.
    @Test func matchingOnAllCoresMatchesMatchingInTurn() {
        var references: [SharedPhotoRecovery.Reference] = [], vectors: [UUID: [Float]] = [:], looks: [UUID: SharedPhotoRecovery.Light] = [:]
        // Two hundred photos over four days, five in a row of each scene.
        for k in 0..<200 {
            let id = UUID()
            references.append(.init(id: id, time: hour(Double(k) * 0.45), coordinate: place(k / 5)))
            vectors[id] = near(unit(10_000 + k / 5), distance: 0.03, towards: 20_000 + k)
            if k % 3 != 0 { looks[id] = k % 2 == 0 ? .dark : .bright }
        }
        // Eight rooms, each seen twice six hours apart on one day: no clear match, one stay.
        for room in 0..<8 {
            for n in 0..<6 {
                let id = UUID()
                references.append(.init(id: id, time: hour(3 + Double(room) * 11 + (n < 3 ? 0 : 6) + Double(n) * 0.05), coordinate: place(60 + room)))
                vectors[id] = near(unit(50_000 + room), distance: 0.02, towards: 60_000 + room * 10 + n)
                if n % 2 == 0 { looks[id] = n % 4 == 0 ? .dark : .bright }
            }
        }
        references.sort { $0.time < $1.time }
        let matrix = references.flatMap { vectors[$0.id]! }
        let norms = references.map { reference in vectors[reference.id]!.reduce(Float(0)) { $0 + $1 * $1 } }
        let measured = SharedPhotoRecovery.Matcher.calibrate(references: references, matrix: matrix, norms: norms, dimension: 32, width: 4)
        #expect(measured == SharedPhotoRecovery.Matcher.calibrate(references: references, matrix: matrix, norms: norms, dimension: 32, width: 1))
        #expect(measured.unrelated != nil)

        let matcher = SharedPhotoRecovery.Matcher(references: references, vectors: vectors, trip: trip)
        var targets: [SharedPhotoRecovery.Target] = []
        for n in 0..<60 {
            let scene = 10_000 + (n * 7) % 40
            let target: SharedPhotoRecovery.Target
            if n % 3 == 0 {
                // A photo a tool stamped: placed by the stay of the photos it resembles.
                target = .init(id: UUID(), detection: SharedPhotoDetection(reasons: [.placeholderTime, .noCamera], channel: nil,
                    latestCapture: hour(10_000), boundBasis: .fileDate, sequence: nil, needsTime: true, needsPlace: true))
                looks[target.id] = n % 2 == 0 ? .dark : .bright
            } else {
                target = received(sent: hour(95))
            }
            let seen = n % 3 == 0 ? unit(50_000 + (n / 3) % 8) : unit(scene)
            vectors[target.id] = n % 5 == 4 ? unit(30_000 + n) : near(seen, distance: 0.02 + Double(n % 4) * 0.01, towards: 40_000 + n)
            targets.append(target)
        }
        var asked: [[UUID]] = [[], []]
        let together = SharedPhotoRecovery.matched(targets: targets, vectors: vectors, hashes: [:], matcher: matcher, extra: [:],
            light: { asked[0].append($0); return looks[$0] }, width: 4)
        let plain = SharedPhotoRecovery.matched(targets: targets, vectors: vectors, hashes: [:], matcher: matcher, extra: [:],
            light: { asked[1].append($0); return looks[$0] }, width: 1)
        #expect(together == plain && together.count >= 20)
        #expect(together.values.contains { $0.rule == .sameStay } && together.values.contains { $0.rule != .sameStay })
        // Under the self-check the in-turn match runs after the parallel one and asks again.
        #expect(Array(asked[0].prefix(asked[1].count)) == asked[1] && !asked[1].isEmpty)
    }

    @Test func aCopyOfTheTravellersPhotoTakesItsTimeAndPlace() throws {
        let (references, base) = library()
        var vectors = base
        let target = received(sent: hour(80))
        vectors[target.id] = near(vectors[references[9].id]!, distance: 0.03, towards: 500)
        let result = SharedPhotoRecovery.recover(targets: [target], vectors: vectors, references: references, trip: trip)
        let estimate = try #require(result.estimates[target.id])
        #expect(estimate.rule == .sameImage && estimate.time == references[9].time && estimate.coordinate == references[9].coordinate)
        #expect(estimate.witnessPhotoIDs.first == references[9].id && estimate.confidence >= 0.85)
    }

    @Test func aPhotoTakenAfterItWasSentIsNeverTheMatch() {
        let (references, vectors) = library()
        var all = vectors
        // The copy of a photo from hour 60, but the name says it was sent at hour 40.
        let target = received(sent: hour(40))
        all[target.id] = near(vectors[references[15].id]!, distance: 0.03, towards: 501)
        let result = SharedPhotoRecovery.recover(targets: [target], vectors: all, references: references, trip: trip)
        #expect(result.estimates[target.id] == nil)
    }

    @Test func anotherViewOfTheSameSceneGivesThoseHoursAndThatArea() throws {
        var (references, vectors) = library()
        // A burst at hour 41 near the hour-40 photo: the same scene from a few angles.
        let scene = vectors[references[10].id]!
        for (n, minutes) in [12.0, 25].enumerated() {
            let id = UUID()
            references.append(.init(id: id, time: hour(40).addingTimeInterval(minutes * 60),
                coordinate: try GeoCoordinate(latitude: 10.1 + Double(n) * 0.001, longitude: 20)))
            vectors[id] = near(scene, distance: 0.15, towards: 600 + n)
        }
        let target = received(sent: hour(90))
        vectors[target.id] = near(scene, distance: 0.3, towards: 700)
        let result = SharedPhotoRecovery.recover(targets: [target], vectors: vectors, references: references, trip: trip)
        let estimate = try #require(result.estimates[target.id])
        #expect(estimate.rule == .sameScene)
        #expect(estimate.earliest >= hour(40) && estimate.latest <= hour(40.5) && estimate.time >= hour(40))
        #expect(estimate.coordinate != nil && (estimate.radiusMeters ?? 0) >= 150 && estimate.confidence < 0.8)
    }

    @Test func aCopyIsFoundByItsPixelHashWhenTheFeatureDrifts() throws {
        let (references, base) = library()
        var vectors = base, hashes: [UUID: UInt64] = [:]
        for (k, reference) in references.enumerated() { hashes[reference.id] = UInt64(k + 1) &* 0x9E37_79B9_7F4A_7C15 }
        let target = received(sent: hour(80))
        // Recompression moved the feature past the same-image distance; the hash differs in two bits.
        vectors[target.id] = near(vectors[references[9].id]!, distance: 0.4, towards: 502)
        hashes[target.id] = hashes[references[9].id]! ^ 0b101
        let result = SharedPhotoRecovery.recover(targets: [target], vectors: vectors, hashes: hashes, references: references, trip: trip)
        let estimate = try #require(result.estimates[target.id])
        #expect(estimate.rule == .sameImage && estimate.time == references[9].time && estimate.distances == [2.0 / 64])
        // The same picture on another day as well (a photo sent twice): the hash says neither.
        hashes[references[16].id] = hashes[references[9].id]
        let twice = SharedPhotoRecovery.recover(targets: [target], vectors: vectors, hashes: hashes, references: references, trip: trip)
        #expect(twice.estimates[target.id]?.rule != .sameImage)
    }

    @Test func aViewSeenOnTwoDaysSaysNeither() {
        let (references, base) = library()
        var vectors = base
        // The same hotel room on day one and day three.
        let room = vectors[references[2].id]!
        vectors[references[14].id] = near(room, distance: 0.08, towards: 800)
        let target = received(sent: hour(95))
        vectors[target.id] = near(room, distance: 0.05, towards: 801)
        let result = SharedPhotoRecovery.recover(targets: [target], vectors: vectors, references: references, trip: trip)
        #expect(result.estimates[target.id] == nil)
    }

    @Test func photosReceivedTogetherFillTheMomentsBetweenTheirMatches() throws {
        let (references, base) = library()
        var vectors = base
        let sent = hour(70)
        let first = received(sent: sent, sequence: 1), middle = received(sent: sent.addingTimeInterval(1), sequence: 2),
            last = received(sent: sent.addingTimeInterval(2), sequence: 3)
        vectors[first.id] = near(vectors[references[12].id]!, distance: 0.02, towards: 900)   // hour 48
        vectors[last.id] = near(vectors[references[13].id]!, distance: 0.02, towards: 901)    // hour 52
        vectors[middle.id] = unit(999)
        let result = SharedPhotoRecovery.recover(targets: [first, middle, last], vectors: vectors, references: references, trip: trip)
        let estimate = try #require(result.estimates[middle.id])
        #expect(estimate.rule == .batchOrder && estimate.time == hour(50) && estimate.coordinate == nil)
        #expect(estimate.witnessPhotoIDs == [first.id, last.id])
    }

    @Test func photosWithoutAMessengerNameAreNeverOrderedByTheirFileDates() {
        // Copied together from a drive: their file dates are seconds apart in copy order, not capture order.
        let (references, base) = library()
        var vectors = base
        let sent = hour(70)
        let first = received(sent: sent, channel: nil), middle = received(sent: sent.addingTimeInterval(1), channel: nil),
            last = received(sent: sent.addingTimeInterval(2), channel: nil)
        vectors[first.id] = near(vectors[references[12].id]!, distance: 0.02, towards: 900)
        vectors[last.id] = near(vectors[references[13].id]!, distance: 0.02, towards: 901)
        vectors[middle.id] = unit(999)
        let result = SharedPhotoRecovery.recover(targets: [first, middle, last], vectors: vectors, references: references, trip: trip)
        #expect(result.estimates[first.id] != nil && result.estimates[middle.id] == nil)
    }

    @Test func aSceneSeenOftenOnOneDayAndAgainOnAnotherSaysNeither() {
        var (references, vectors) = library()
        // Ten photos of the same room on day one, three on day three: the day-three ones are farther
        // than the eight nearest, but they still say the room does not tell the day.
        let room = unit(1_000)
        for n in 0..<10 {
            let id = UUID()
            references.append(.init(id: id, time: hour(2).addingTimeInterval(Double(n) * 60), coordinate: place(30)))
            vectors[id] = near(room, distance: 0.015, towards: 1_100 + n)
        }
        for n in 0..<3 {
            let id = UUID()
            references.append(.init(id: id, time: hour(50).addingTimeInterval(Double(n) * 60), coordinate: place(31)))
            vectors[id] = near(room, distance: 0.06, towards: 1_200 + n)
        }
        let target = received(sent: hour(95))
        vectors[target.id] = near(room, distance: 0.03, towards: 1_300)
        let result = SharedPhotoRecovery.recover(targets: [target], vectors: vectors, references: references, trip: trip)
        #expect(result.estimates[target.id] == nil)
    }

    @Test func aReceivedPhotoWithItsOwnTimeIsNeverItsOwnMatch() throws {
        var (references, vectors) = library()
        // Received with its time but no position; it lends that time to others, so it is a reference too.
        let target = received(sent: hour(80), knownTime: hour(36).addingTimeInterval(120))
        references.append(.init(id: target.id, time: target.knownTime!, coordinate: nil))
        vectors[target.id] = near(vectors[references[9].id]!, distance: 0.03, towards: 503)
        let result = SharedPhotoRecovery.recover(targets: [target], vectors: vectors, references: references, trip: trip)
        let estimate = try #require(result.estimates[target.id])
        #expect(!estimate.witnessPhotoIDs.contains(target.id) && estimate.witnessPhotoIDs.first == references[9].id)
        #expect(estimate.coordinate == references[9].coordinate)
    }

    @Test func onlyClearMatchesBringAPhotoIntoTheTrip() {
        let base = SharedPhotoRecovery.Estimate(rule: .sameImage, time: hour(1), earliest: hour(1), latest: hour(1), coordinate: nil,
            radiusMeters: nil, confidence: 0.9, witnessPhotoIDs: [], distances: [])
        #expect(SharedPhotoRecovery.joins(base))
        let weakScene = SharedPhotoRecovery.Estimate(rule: .sameScene, time: hour(1), earliest: hour(1), latest: hour(1), coordinate: nil,
            radiusMeters: nil, confidence: 0.45, witnessPhotoIDs: [], distances: [])
        let model = SharedPhotoRecovery.Estimate(rule: .localModel, time: hour(1), earliest: hour(1), latest: hour(1), coordinate: nil,
            radiusMeters: nil, confidence: 0.5, witnessPhotoIDs: [], distances: [])
        let between = SharedPhotoRecovery.Estimate(rule: .batchOrder, time: hour(1), earliest: hour(1), latest: hour(1), coordinate: nil,
            radiusMeters: nil, confidence: 0.3, witnessPhotoIDs: [], distances: [])
        #expect(!SharedPhotoRecovery.joins(weakScene) && !SharedPhotoRecovery.joins(model) && !SharedPhotoRecovery.joins(between))
    }

    @Test func theModelIsOfferedPlacesFromTheDaysBeforeThePhotoWasSent() throws {
        let (references, vectors) = library()
        let matcher = SharedPhotoRecovery.Matcher(references: references, vectors: vectors, trip: trip)
        let target = received(sent: hour(90))
        let window = matcher.questionWindow(for: target)
        #expect(window.end == hour(90) && window.start == hour(42))
        let candidates = matcher.placeCandidates(for: target, vector: unit(11))
        #expect(candidates.count == 3 && candidates.allSatisfy { $0.start >= hour(42) })
        let chosen = try #require(SharedPhotoRecovery.modelEstimate(candidates[0], confidence: 0.9, matcher: matcher))
        #expect(chosen.rule == .localModel && chosen.confidence <= 0.5)
    }

    @Test func theTravellersPhotosJustBeforeASendingAreReadFirst() {
        let (references, _) = library()
        let order = LibrarySession.featureOrder(references: references, targets: [received(sent: hour(30))], trip: trip)
        // Nothing after the last moment a received photo could be from.
        #expect(order.count == 8 && order.first == references[7].id && order.last == references[0].id)
    }

    @Test func thePhotoIsReadAndTheModelAskedOnce() async throws {
        let (references, base) = library()
        var vectors = base
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("JourneyAsk-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        var target = received(sent: hour(90))
        // Not a match, but close enough to one of the trip's places for the model to be shown it.
        vectors[target.id] = near(vectors[references[20].id]!, distance: 0.6, towards: 1_400)
        for (n, id) in ([target.id] + references.map(\.id)).enumerated() {
            try SharedPhotoLibraryTests.writePhoto(folder.appendingPathComponent("\(id.uuidString).jpg"), seed: n, width: 64, height: 48,
                quality: 0.8, wallTime: nil)
        }
        let matcher = SharedPhotoRecovery.Matcher(references: references, vectors: vectors, trip: trip)
        let questions = SharedPhotoLibraryTests.Counter(), reads = SharedPhotoLibraryTests.Tally()
        func questioner(_ model: String, answer: Int?) -> SharedPhotoQuestioner {
            SharedPhotoQuestioner(model: model) { _, _ in
                await questions.increment()
                return answer.map { SharedPhotoPlaceChooser.Choice(index: $0, confidence: 0.9, model: model) }
            }
        }
        var readings = SharedPhotoReadings()
        func ask(_ who: SharedPhotoQuestioner) async throws -> [UUID: SharedPhotoRecovery.Estimate] {
            var targets = [target]
            let result = try await LibrarySession.askLocalModel(targets: &targets, open: [0], vectors: vectors, matcher: matcher, zone: .gmt,
                questioner: who, readings: &readings, limit: 24, thumbnail: { folder.appendingPathComponent("\($0.uuidString).jpg") },
                recognize: { _ in reads.increment(); return [] })
            target = targets[0]
            return result.extra
        }
        let first = try await ask(questioner("gemma", answer: 0))
        #expect(first[target.id]?.rule == .localModel && first[target.id]?.coordinate != nil)
        let again = try await ask(questioner("gemma", answer: 1))
        #expect(again == first)   // the kept answer, not a new one
        #expect(await questions.value == 1)
        // Another model is a new question; a model that did not answer is asked again next time.
        _ = try await ask(questioner("other", answer: nil))
        _ = try await ask(questioner("other", answer: nil))
        #expect(await questions.value == 3)
        #expect(reads.value == 1 && readings.text.count == 1)
        // Kept on disk between runs.
        let file = folder.appendingPathComponent("readings.json")
        readings.save(to: file)
        #expect(SharedPhotoReadings.load(file).answers.count == 1)
    }

    /// The text of the photos read ahead on all cores is the text read one photo at a time: the same
    /// readings, days and answers are kept, also when the questions run out partway and the photos
    /// read ahead past that point are let go.
    @Test func readingAheadOnAllCoresKeepsWhatReadingInTurnKeeps() async throws {
        let (references, base) = library()
        var vectors = base
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("JourneyAskAhead-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let targets = (0..<16).map { _ in received(sent: hour(90)) }
        for (n, target) in targets.enumerated() {
            vectors[target.id] = near(vectors[references[2 + n % 20].id]!, distance: 0.6, towards: 1_400 + n)
        }
        for (n, id) in (targets.map(\.id) + references.map(\.id)).enumerated() {
            try SharedPhotoLibraryTests.writePhoto(folder.appendingPathComponent("\(id.uuidString).jpg"), seed: n, width: 64, height: 48,
                quality: 0.8, wallTime: nil)
        }
        let matcher = SharedPhotoRecovery.Matcher(references: references, vectors: vectors, trip: trip)
        @Sendable func mark(_ data: Data) -> Int { data.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF } }
        // Some photos show a ticket of one of the trip's days, some answer, and each takes its own time to read.
        let questioner = SharedPhotoQuestioner(model: "stand-in") { image, _ in
            let m = mark(image)
            return m % 3 == 0 ? nil : SharedPhotoPlaceChooser.Choice(index: m % 2, confidence: 0.9, model: "stand-in")
        }
        func run(width: Int, limit: Int) async throws -> (extra: [UUID: SharedPhotoRecovery.Estimate], changed: Bool,
            targets: [SharedPhotoRecovery.Target], text: [String: [String]], answers: [String: SharedPhotoReadings.Answer], reads: Int) {
            let reads = SharedPhotoLibraryTests.Tally()
            var readings = SharedPhotoReadings(), kept = targets
            let result = try await LibrarySession.askLocalModel(targets: &kept, open: Array(kept.indices), vectors: vectors, matcher: matcher,
                zone: .gmt, questioner: questioner, readings: &readings, limit: limit,
                thumbnail: { folder.appendingPathComponent("\($0.uuidString).jpg") }, width: width,
                recognize: { data in
                    reads.increment()
                    let m = mark(data)
                    usleep(UInt32(m % 7) * 1_000)
                    return m % 4 == 0 ? ["승차권", "2025년 4월 \(16 + m % 3)일 09:30"] : ["photo \(m)"]
                })
            return (result.extra, result.readingsChanged, kept, readings.text, readings.answers, reads.value)
        }
        for limit in [3, 24] {
            let plain = try await run(width: 1, limit: limit), wide = try await run(width: 4, limit: limit)
            #expect(plain.extra == wide.extra && plain.changed == wide.changed && plain.targets == wide.targets)
            #expect(plain.text == wide.text && plain.answers == wide.answers)
            #expect(plain.reads == plain.text.count && wide.reads >= wide.text.count)
            if limit == 3 { #expect(plain.text.count < targets.count && wide.reads > wide.text.count) }
            else { #expect(plain.text.count == targets.count && !plain.extra.isEmpty && plain.targets.contains { $0.dayHint != nil }) }
        }
    }

    @Test func aTicketDateNamesTheDay() {
        let zone = TimeZone(identifier: "Asia/Seoul")!
        let days = SharedPhotoRecovery.ticketDays(in: ["급행 승차권", "2025년 4월 16일 09:30", "Ardenvale → Brightmoor"], trip: trip, zone: zone)
        #expect(days.count == 1)
        #expect(SharedPhotoRecovery.ticketDays(in: ["16 Apr 2025", "2025.04.17"], trip: trip, zone: zone).count == 2)
        // A date outside the trip says nothing.
        #expect(SharedPhotoRecovery.ticketDays(in: ["2001-01-01"], trip: trip, zone: zone).isEmpty)
    }
}

struct SharedPhotoFeatureStoreTests {
    /// The library's thumbnail of a file: 640 px, upright, as the import makes it.
    func thumbnail(_ url: URL) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 640] as CFDictionary))
    }

    @Test func aResizedRecompressedCopyKeepsItsPixelHash() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("JourneyHash-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("own.jpg"), copy = folder.appendingPathComponent("KakaoTalk_copy.jpg")
        let other = folder.appendingPathComponent("other.jpg")
        try SharedPhotoLibraryTests.writePhoto(original, seed: 7, width: 1200, height: 800, quality: 0.95, wallTime: "2026:06:14 10:00:00")
        try SharedPhotoLibraryTests.writePhoto(copy, seed: 7, width: 960, height: 640, quality: 0.6, wallTime: nil)
        try SharedPhotoLibraryTests.writePhoto(other, seed: 8, width: 1200, height: 800, quality: 0.95, wallTime: nil)
        let a = try #require(SharedPhotoFeatureStore.differenceHash(thumbnail(original)))
        let b = try #require(SharedPhotoFeatureStore.differenceHash(thumbnail(copy)))
        let c = try #require(SharedPhotoFeatureStore.differenceHash(thumbnail(other)))
        #expect((a ^ b).nonzeroBitCount <= SharedPhotoRecovery.Matcher.sameHashBits)
        #expect((a ^ c).nonzeroBitCount > 16)
        // A plain picture says nothing.
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.4, green: 0.6, blue: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        #expect(SharedPhotoFeatureStore.differenceHash(try #require(context.makeImage())) == nil)
    }

    /// Thumbnails worked on several at once give the features, hashes, missing photos and cache that
    /// working on them one at a time gives.
    @Test(.enabled(if: EngineAvailability.photoFeatures)) func featuresComputedTogetherMatchFeaturesComputedInTurn() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("JourneyFeatures-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        var urls: [UUID: URL] = [:], ids: [UUID] = []
        for n in 0..<21 {
            let id = UUID(), url = folder.appendingPathComponent("\(n).jpg")
            ids.append(id); urls[id] = url
            if n == 5 { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true); try Data("not a picture".utf8).write(to: url); continue }
            if n == 9 { continue }   // no thumbnail
            try SharedPhotoLibraryTests.writePhoto(url, seed: 100 + n % 17, width: 640, height: 427, quality: 0.8, wallTime: nil)
        }
        let plainCache = folder.appendingPathComponent("plain.bin"), togetherCache = folder.appendingPathComponent("together.bin")
        let plain = try await SharedPhotoFeatureStore.vectors(for: ids, thumbnail: { urls[$0]! }, cache: plainCache, limit: 100, width: 1)
        var steps: [Int] = []
        let together = try await SharedPhotoFeatureStore.vectors(for: ids, thumbnail: { urls[$0]! }, cache: togetherCache, limit: 100, width: 4,
            progress: { done, _ in steps.append(done) })
        #expect(plain.computed == 19 && plain.missing == [ids[5], ids[9]])
        #expect(together.vectors == plain.vectors && together.hashes == plain.hashes)
        #expect(together.computed == plain.computed && together.missing == plain.missing)
        // Twenty thumbnails to work on (one photo has none): progress told as one at a time told it.
        #expect(steps == [0, 16, 20])
        let kept = SharedPhotoFeatureStore.load(togetherCache), plainKept = SharedPhotoFeatureStore.load(plainCache)
        #expect(kept.count == 19 && kept.keys == plainKept.keys)
        #expect(kept.allSatisfy { id, entry in plainKept[id].map { $0.values == entry.values && $0.scale == entry.scale && $0.hash == entry.hash } ?? false })
        // A limit leaves the rest for a later run, either way.
        let limitedPlain = try await SharedPhotoFeatureStore.vectors(for: ids, thumbnail: { urls[$0]! },
            cache: folder.appendingPathComponent("limited-plain.bin"), limit: 7, width: 1)
        let limited = try await SharedPhotoFeatureStore.vectors(for: ids, thumbnail: { urls[$0]! },
            cache: folder.appendingPathComponent("limited.bin"), limit: 7, width: 4)
        #expect(limited.vectors == limitedPlain.vectors && limited.missing == limitedPlain.missing && limited.computed == limitedPlain.computed)
        // Kept features are looked up in runs side by side: over more photos than one run holds, some kept,
        // some without a thumbnail, some still to do, the next ones done are the ones done in turn.
        let many = Array(Array(repeating: ids, count: 4).joined())
        let resumedPlainCache = folder.appendingPathComponent("resumed-plain.bin"), resumedCache = folder.appendingPathComponent("resumed.bin")
        try FileManager.default.copyItem(at: folder.appendingPathComponent("limited-plain.bin"), to: resumedPlainCache)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("limited-plain.bin"), to: resumedCache)
        let resumedPlain = try await SharedPhotoFeatureStore.vectors(for: many, thumbnail: { urls[$0]! }, cache: resumedPlainCache, limit: 3, width: 1)
        let resumed = try await SharedPhotoFeatureStore.vectors(for: many, thumbnail: { urls[$0]! }, cache: resumedCache, limit: 3, width: 4)
        #expect(resumedPlain.vectors.count == 8 && resumedPlain.computed == 2 && resumedPlain.missing == [ids[5], ids[9]])
        #expect(resumed.vectors == resumedPlain.vectors && resumed.hashes == resumedPlain.hashes)
        #expect(resumed.missing == resumedPlain.missing && resumed.computed == resumedPlain.computed)
    }

    @Test func featuresAreKeptCompactlyAndReadBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("JourneyFeatures-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = folder.appendingPathComponent("features.bin")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = UUID(), b = UUID()
        let vector: [Float] = (0..<768).map { Float(sin(Double($0))) * 0.05 }
        var first = SharedPhotoFeatureStore.quantize(vector, key: .init(bytes: 10, modified: 1))
        first.hash = 0x3274_D165_C5C5_CBC8
        let entries = [a: first, b: SharedPhotoFeatureStore.quantize(vector.reversed(), key: .init(bytes: 11, modified: 2))]
        SharedPhotoFeatureStore.save(entries, to: cache)
        let loaded = SharedPhotoFeatureStore.load(cache)
        #expect(loaded.count == 2 && loaded[a]?.key == .init(bytes: 10, modified: 1))
        #expect(loaded[a]?.hash == 0x3274_D165_C5C5_CBC8 && loaded[b]?.hash == 0)
        let restored = try #require(loaded[a]).values.map { Float($0) * loaded[a]!.scale }
        let error = zip(vector, restored).map { abs($0 - $1) }.max() ?? 1
        #expect(error < 0.001)
    }
}

/// The whole path on a synthetic library: the received photo is found, placed at the moment of the
/// traveller's photo it copies, and the estimate stays an estimate the owner can take back.
struct SharedPhotoLibraryTests {
    /// A JPEG of coloured shapes, distinct per seed, with or without the camera's metadata.
    static func writePhoto(_ url: URL, seed: Int, width: Int, height: Int, quality: Double, wallTime: String?,
        camera: Bool = true, gps: Bool = true) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        var state = UInt64(seed * 7919 + 13)
        func next() -> CGFloat { state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return CGFloat((state >> 33) % 1000) / 1000 }
        context.setFillColor(CGColor(red: next(), green: next(), blue: next(), alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = CGFloat(width) / 1200
        for _ in 0..<30 {
            context.setFillColor(CGColor(red: next(), green: next(), blue: next(), alpha: 1))
            let rect = CGRect(x: next() * CGFloat(width), y: next() * CGFloat(height), width: next() * 400 * scale, height: next() * 400 * scale)
            if next() > 0.5 { context.fillEllipse(in: rect) } else { context.fill(rect) }
        }
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let wallTime {
            properties[kCGImagePropertyExifDictionary] = [kCGImagePropertyExifDateTimeOriginal: wallTime, "OffsetTimeOriginal": "+09:00"]
            if camera { properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X-T5"] }
            if gps {
                properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 33.5, kCGImagePropertyGPSLatitudeRef: "S",
                    kCGImagePropertyGPSLongitude: 151.2 + Double(seed) * 0.01, kCGImagePropertyGPSLongitudeRef: "E"]
            }
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -120)], ofItemAtPath: url.path)
    }

    // 2026-06-14 00:00 +09:00 to 2026-06-16 00:00 +09:00.
    let tripStart = Date(timeIntervalSince1970: 1_781_362_800)
    func kst(_ hours: Double) -> Date { tripStart.addingTimeInterval(hours * 3600) }

    @Test(.enabled(if: EngineAvailability.photoFeatures)) func aReceivedCopyIsPlacedAtTheMomentOfTheTravellersPhoto() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        let hours = ["09", "12", "15", "18"]
        for (n, hour) in hours.enumerated() {
            try Self.writePhoto(f.source.appendingPathComponent("own-\(n).jpg"), seed: n + 1, width: 1200, height: 800, quality: 0.9,
                wallTime: "2026:06:14 \(hour):00:00")
        }
        // The hour-15 photo, sent back by a companion that evening: resized and stripped.
        try Self.writePhoto(f.source.appendingPathComponent("KakaoTalk_20260614_213000123.jpg"), seed: 3, width: 1280, height: 853,
            quality: 0.8, wallTime: nil)
        // A copy of the hour-12 photo received a week later, which the trip does not hold yet.
        try Self.writePhoto(f.source.appendingPathComponent("KakaoTalk_20260621_100000456.jpg"), seed: 2, width: 1280, height: 853,
            quality: 0.8, wallTime: nil)
        let session = try LibrarySession.create(at: f.library, title: "Shared photos")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let byName = Dictionary(uniqueKeysWithValues: photos.map { ($0.filename, $0.id) })
        let copy = try #require(byName["KakaoTalk_20260614_213000123.jpg"]), later = try #require(byName["KakaoTalk_20260621_100000456.jpg"])
        let trip = try await session.saveTrip(title: "Ardenvale", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: photos.map(\.id).filter { $0 != later }, evidenceSourceIDs: [])

        let plan = try await session.prepareSharedPhotoRecovery(tripID: trip.trip.id)
        #expect(Set(plan.targets.map(\.id)) == [copy, later] && plan.references.count == 4)
        #expect(plan.targets.first { $0.id == later }?.joinsTrip == true)

        let outcome = try await session.recoverSharedPhotos(tripID: trip.trip.id)
        #expect(outcome.received == 1 && outcome.estimated == 2 && outcome.joined == 1 && outcome.timesChanged == 2)
        let estimates = try await session.sharedPhotoEstimates(tripID: trip.trip.id)
        #expect(estimates[copy]?.estimate?.rule == .sameImage && estimates[copy]?.estimate?.time == kst(15))
        #expect(estimates[copy]?.explanation.contains("원본 사진은 그대로") == true)
        let workspace = try await session.tripWorkspace(tripID: trip.trip.id)
        #expect(workspace.photos.first { $0.id == copy }?.time == kst(15))
        #expect(workspace.photos.first { $0.id == later }?.time == kst(12))
        // Shown as inferred on the map: an estimate, never the photo's own GPS.
        let placements = try await session.sharedPhotoPlacements(tripID: trip.trip.id)
        #expect(placements[copy]?.coordinate != nil && workspace.photos.first { $0.id == copy }?.coordinate == nil)
        // An inferred time: never labelled, offered as a reference or exported as the owner's or a recorded one.
        let snapshot = try await session.snapshot()
        let display = PhotoCaptureDisplayIndex(photos: snapshot.photos, clockRevisions: snapshot.temporal.clockRevisions)
        #expect(display.value(for: copy)?.basis == .inferred && display.value(for: copy)?.instant == kst(15))
        let clockReferences = try PhotoClockReferenceIndex(photos: snapshot.photos, clockRevisions: snapshot.temporal.clockRevisions,
            excludingPhotoID: UUID(), timeZoneID: "Asia/Seoul")
        #expect(!clockReferences.photoIDs.contains(copy) && clockReferences.photoIDs.count == 4)
        let sidecar = try String(contentsOf: try await session.exportSidecar(photoID: copy, to: f.root), encoding: .utf8)
        #expect(!sidecar.contains("exif:DateTimeOriginal") && !sidecar.contains("xmp:CreateDate"))
        #expect(sidecar.contains("journey:estimatedCaptureTime") && sidecar.contains("journey:estimatedCaptureTimeIsObservation=\"false\""))

        // The same run again writes nothing new.
        let again = try await session.recoverSharedPhotos(tripID: trip.trip.id)
        #expect(again.timesChanged == 0 && again.joined == 0)

        // The owner rejects one estimate: its time comes back off and it is not estimated again.
        try await session.rejectSharedPhotoEstimate(tripID: trip.trip.id, photoID: copy)
        #expect(try await session.tripWorkspace(tripID: trip.trip.id).photos.first { $0.id == copy }?.time == nil)
        let afterReject = try await session.prepareSharedPhotoRecovery(tripID: trip.trip.id)
        #expect(!afterReject.targets.contains { $0.id == copy } && afterReject.settledPhotoIDs.contains(copy))
        // And confirms the other: it becomes the owner's own time, and the place its pin showed is pinned.
        let shown = try #require(try await session.sharedPhotoPlacements(tripID: trip.trip.id)[later]?.coordinate)
        try await session.confirmSharedPhotoEstimate(tripID: trip.trip.id, photoID: later)
        let afterConfirm = try await session.prepareSharedPhotoRecovery(tripID: trip.trip.id)
        #expect(!afterConfirm.targets.contains { $0.id == later })
        #expect(try await session.tripWorkspace(tripID: trip.trip.id).photos.first { $0.id == later }?.time == kst(12))
        let confirmed = try await session.snapshot()
        #expect(confirmed.temporal.locationRevision(for: later)?.manualAnchor?.coordinate == shown)
        #expect(PhotoCaptureDisplayIndex(photos: confirmed.photos, clockRevisions: confirmed.temporal.clockRevisions).value(for: later)?.basis == .humanReported)

        // Undo: the estimate is the app's again, at the same moment, and the pin is gone.
        try await session.reopenSharedPhotoEstimate(tripID: trip.trip.id, photoID: later)
        let reopened = try await session.snapshot()
        #expect(try await session.sharedPhotoEstimates(tripID: trip.trip.id)[later]?.ownerDecision == nil)
        #expect(reopened.temporal.locationRevision(for: later)?.manualAnchor == nil)
        #expect(PhotoCaptureDisplayIndex(photos: reopened.photos, clockRevisions: reopened.temporal.clockRevisions).value(for: later)?.basis == .inferred)
        #expect(try await session.tripWorkspace(tripID: trip.trip.id).photos.first { $0.id == later }?.time == kst(12))
        #expect(try await session.sharedPhotoPlacements(tripID: trip.trip.id)[later]?.coordinate == shown)
        // And the rejection too: the copy is back at its estimated moment.
        try await session.reopenSharedPhotoEstimate(tripID: trip.trip.id, photoID: copy)
        #expect(try await session.tripWorkspace(tripID: trip.trip.id).photos.first { $0.id == copy }?.time == kst(15))
    }

    @Test(.enabled(if: EngineAvailability.photoFeatures)) func aReceivedOriginalWithItsTimeButNoPlaceTakesTheAreaOfTheTravellersPhoto() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        for (n, hour) in ["09", "12", "15", "18"].enumerated() {
            try Self.writePhoto(f.source.appendingPathComponent("own-\(n).jpg"), seed: n + 1, width: 1200, height: 800, quality: 0.9,
                wallTime: "2026:06:14 \(hour):00:00")
        }
        // Sent as an original (its own capture time, not the moment in the name), with location off.
        try Self.writePhoto(f.source.appendingPathComponent("KakaoTalk_20260614_213000123.jpg"), seed: 3, width: 1280, height: 853,
            quality: 0.8, wallTime: "2026:06:14 15:00:40", camera: false, gps: false)
        let session = try LibrarySession.create(at: f.library, title: "Shared photos")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let received = try #require(photos.first { $0.filename.hasPrefix("KakaoTalk") }?.id)
        let own = try #require(photos.first { $0.filename == "own-2.jpg" })
        let trip = try await session.saveTrip(title: "Ardenvale", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        let plan = try await session.prepareSharedPhotoRecovery(tripID: trip.trip.id)
        #expect(plan.targets.first { $0.id == received }?.knownTime != nil)
        let outcome = try await session.recoverSharedPhotos(tripID: trip.trip.id)
        #expect(outcome.estimated == 1 && outcome.timesChanged == 0)
        let estimate = try #require(try await session.sharedPhotoEstimates(tripID: trip.trip.id)[received]?.estimate)
        #expect(!estimate.witnessPhotoIDs.contains(received) && estimate.witnessPhotoIDs.contains(own.id))
        let expected = try GeoCoordinate(latitude: try #require(own.metadata.latitude), longitude: try #require(own.metadata.longitude))
        #expect(try await session.sharedPhotoPlacements(tripID: trip.trip.id)[received]?.coordinate == expected)
    }

    @Test(.enabled(if: EngineAvailability.photoFeatures)) func nothingIsEstimatedUntilEveryPhotoItCouldMatchHasItsFeature() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        for (n, hour) in ["09", "12", "15", "18"].enumerated() {
            try Self.writePhoto(f.source.appendingPathComponent("own-\(n).jpg"), seed: n + 1, width: 1200, height: 800, quality: 0.9,
                wallTime: "2026:06:14 \(hour):00:00")
        }
        try Self.writePhoto(f.source.appendingPathComponent("KakaoTalk_20260614_213000123.jpg"), seed: 3, width: 1280, height: 853,
            quality: 0.8, wallTime: nil)
        let session = try LibrarySession.create(at: f.library, title: "Shared photos")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let copy = try #require(photos.first { $0.filename.hasPrefix("KakaoTalk") }?.id)
        let trip = try await session.saveTrip(title: "Ardenvale", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        // Two features per run: the received photo and one of the traveller's.
        let first = try await session.recoverSharedPhotos(tripID: trip.trip.id, featureLimit: 2)
        #expect(first.pendingFeatures == 3 && first.estimated == 0 && first.timesChanged == 0)
        #expect(try await session.sharedPhotoEstimates(tripID: trip.trip.id).isEmpty)
        let second = try await session.recoverSharedPhotos(tripID: trip.trip.id)
        #expect(second.pendingFeatures == 0 && second.estimated == 1)
        #expect(try await session.tripWorkspace(tripID: trip.trip.id).photos.first { $0.id == copy }?.time == kst(15))
    }

    actor Counter {
        var value = 0
        func increment() { value += 1 }
    }
    /// A count kept from any thread.
    final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    @Test(.enabled(if: EngineAvailability.photoFeatures)) func aPhotoTakenOutOfTheTripIsNotBroughtBack() async throws {
        let f = try ArchiveFixture(); defer { f.clean() }
        for (n, hour) in ["09", "12", "15", "18"].enumerated() {
            try Self.writePhoto(f.source.appendingPathComponent("own-\(n).jpg"), seed: n + 1, width: 1200, height: 800, quality: 0.9,
                wallTime: "2026:06:14 \(hour):00:00")
        }
        try Self.writePhoto(f.source.appendingPathComponent("KakaoTalk_20260614_213000123.jpg"), seed: 3, width: 1280, height: 853,
            quality: 0.8, wallTime: nil)
        let session = try LibrarySession.create(at: f.library, title: "Shared photos")
        _ = try await session.reference(folder: f.source, minimumAge: 0)
        let photos = try await session.snapshot().photos
        let copy = try #require(photos.first { $0.filename.hasPrefix("KakaoTalk") }?.id)
        let first = try await session.saveTrip(title: "Ardenvale", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: photos.map(\.id), evidenceSourceIDs: [])
        _ = try await session.recoverSharedPhotos(tripID: first.trip.id)
        #expect(try await session.tripWorkspace(tripID: first.trip.id).photos.first { $0.id == copy }?.time == kst(15))
        // The owner takes it out: the estimate is withdrawn and it does not come back.
        _ = try await session.saveTrip(id: first.trip.id, title: "Ardenvale", start: tripStart, end: kst(48), timeZoneID: "Asia/Seoul",
            photoIDs: photos.map(\.id).filter { $0 != copy }, evidenceSourceIDs: [])
        let outcome = try await session.recoverSharedPhotos(tripID: first.trip.id)
        #expect(outcome.joined == 0 && outcome.timesChanged == 1)
        #expect(try await session.sharedPhotoEstimates(tripID: first.trip.id)[copy]?.isActive == false)
        let trips = try await session.snapshot().trips.trips
        #expect(trips.first?.trip.photoIDs.contains(copy) == false)
    }
}
