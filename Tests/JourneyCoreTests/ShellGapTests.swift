import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import JourneyCore

struct ShellGapTests {
  @Test func errorsReadInKoreanWithWhatToDoNextAndKeepTheTechnicalTextApart() {
    let database = OwnerErrorText(LibraryError.database("disk I/O error"))
    #expect(database.message == "보관함 데이터를 처리하지 못했습니다." && database.technical == "disk I/O error")
    #expect(database.recovery == .openAnotherLibrary && !database.alertText.contains("disk I/O error") && database.alertText.contains("백업본"))
    let missing = OwnerErrorText(LibraryError.unavailable("/Volumes/SSD/a.jpg"))
    #expect(missing.recovery == .refreshFolders && missing.technical == "/Volumes/SSD/a.jpg")
    // A system error never reaches the owner untranslated.
    let system = OwnerErrorText(NSError(domain: NSCocoaErrorDomain, code: 260, userInfo: [NSLocalizedDescriptionKey: "The file doesn’t exist."]))
    #expect(system.message == "파일이나 폴더를 찾을 수 없습니다." && !system.suggestion.isEmpty)
    #expect(system.technical?.contains("The file doesn’t exist.") == true && system.technical?.contains("260") == true)
    let unknown = OwnerErrorText(NSError(domain: "x", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"]))
    #expect(OwnerErrorText.isKorean(unknown.message) && unknown.technical?.contains("boom") == true)
    // Text that is already Korean is shown as written.
    let korean = OwnerErrorText(LibraryError.temporal("a.jpg에는 보정할 수 있는 촬영 시각이 없습니다."))
    #expect(korean.message.contains("a.jpg에는") && korean.technical == nil && korean.recovery == .none)
  }

  @Test func zoneNamesKeepTheIANAIdentifierAndReadFixedOffsetsAsUTCOffsets() {
    let summer = Date(timeIntervalSince1970: 1_781_161_600)
    #expect(TimeZoneDisplay.name("Pacific/Palau", at: summer) == "Pacific/Palau (UTC+9)")
    // Etc/GMT-9 is nine hours ahead of UTC; its inverted sign is not shown.
    #expect(TimeZoneDisplay.name("Etc/GMT-9") == "UTC+9" && TimeZoneDisplay.name("Etc/GMT+5") == "UTC-5")
    #expect(TimeZoneDisplay.name("Etc/GMT") == "UTC" && TimeZoneDisplay.name("Asia/Kolkata", at: summer) == "Asia/Kolkata (UTC+5:30)")
    #expect(TimeZoneDisplay.name("Not/AZone") == "Not/AZone")
  }

  @Test func localAIFeaturesStayOffUntilTheOwnerTurnsThemOn() throws {
    let name = "shell-gap-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name)); defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("gemma4:12b", forKey: LocalPhotoPlaceJudge.chosenModelKey)   // picking a model turns nothing on
    #expect(!LocalAIFeature.sceneReading.isOn(defaults))
    defaults.set(true, forKey: LocalAIFeature.sceneReading.defaultsKey)
    #expect(LocalAIFeature.sceneReading.isOn(defaults))
  }

  @Test func aNewMacStartsWithLocalAIOffWhileAMacThatUsedJourneyKeepsReadingScenes() throws {
    func fresh() throws -> (UserDefaults, String) {
      let name = "ai-switches-\(UUID().uuidString)"
      return (try #require(UserDefaults(suiteName: name)), name)
    }
    let used = ["lastLibraryBookmark", LocalPhotoPlaceJudge.chosenModelKey]
    // A new install: everything is written down as off, and stays off once its first library is remembered.
    let (new, newName) = try fresh(); defer { new.removePersistentDomain(forName: newName) }
    LocalAIFeature.settleSwitches(in: new, earlierUseKeys: used)
    #expect(LocalAIFeature.allCases.allSatisfy { new.object(forKey: $0.defaultsKey) as? Bool == false })
    new.set(Data([1]), forKey: "lastLibraryBookmark")
    LocalAIFeature.settleSwitches(in: new, earlierUseKeys: used)
    #expect(!LocalAIFeature.sceneReading.isOn(new))
    // A Mac that opened a library before 1.0 and never touched the switch keeps reading scenes.
    let (old, oldName) = try fresh(); defer { old.removePersistentDomain(forName: oldName) }
    old.set(Data([1]), forKey: "lastLibraryBookmark")
    LocalAIFeature.settleSwitches(in: old, earlierUseKeys: used)
    #expect(LocalAIFeature.sceneReading.isOn(old))
    #expect(old.object(forKey: LocalAIFeature.sceneReading.defaultsKey) as? Bool == true)
    // But it no longer reads on its own while idle: that waits for the owner on every Mac.
    #expect(!LocalAIFeature.idleReading.isOn(old))
    // A model picked earlier also counts as earlier use.
    let (picked, pickedName) = try fresh(); defer { picked.removePersistentDomain(forName: pickedName) }
    picked.set("gemma4:12b", forKey: LocalPhotoPlaceJudge.chosenModelKey)
    LocalAIFeature.settleSwitches(in: picked, earlierUseKeys: used)
    #expect(LocalAIFeature.sceneReading.isOn(picked))
    // The owner's own choice is never overwritten, on either kind of Mac.
    let (chose, choseName) = try fresh(); defer { chose.removePersistentDomain(forName: choseName) }
    chose.set(Data([1]), forKey: "lastLibraryBookmark")
    chose.set(false, forKey: LocalAIFeature.sceneReading.defaultsKey)
    LocalAIFeature.settleSwitches(in: chose, earlierUseKeys: used)
    #expect(!LocalAIFeature.sceneReading.isOn(chose))
  }

  @Test func aLostOrUnreadableAnswerIsKeptAndNotAskedAgainUntilTheOwnerDoes() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    for (index, name) in ["a.jpg", "b.jpg", "c.jpg", "d.jpg"].enumerated() {
      _ = try f.photo(name, camera: "Phone", wallTime: "2026:06:14 10:0\(index):00")
    }
    let session = try LibrarySession.create(at: f.library, title: "Outcomes")
    _ = try await session.reference(folder: f.source, minimumAge: 0)
    let photos = try await session.snapshot().photos.sorted { $0.filename < $1.filename }
    let ids = photos.map(\.id)
    let trip = try await session.saveTrip(title: "T", start: Date(timeIntervalSince1970: 1_781_161_600), end: Date(timeIntervalSince1970: 1_782_161_600),
      timeZoneID: "Etc/GMT-9", photoIDs: ids, evidenceSourceIDs: [])
    let answers = Answers([scene("street"), .answerLost(model: "gemma"), .invalid(raw: "{\"setting\": 3}", model: "gemma"), .notSent])
    let result = try await session.readPhotoScenesKeepingOutcomes(ids) { _ in await answers.next() }
    #expect(result.read == 1 && result.unanswered == 2)
    let outcomes = try await session.aiRequestOutcomes(feature: .sceneReading)
    #expect(outcomes.map(\.status) == [.resultUnconfirmed, .invalidAnswer] && outcomes.map(\.label) == ["결과 미확인", "응답 형식 오류"])
    // The unreadable answer is kept exactly as the model wrote it.
    #expect(outcomes[1].rawText == "{\"setting\": 3}" && outcomes[1].photoID == ids[2])
    // Only the request that was never sent is tried again on its own.
    #expect(try await session.unreadScenePhotos(tripID: trip.trip.id) == [ids[3]])
    #expect(try await session.forgetAIRequestOutcomes(feature: .sceneReading) == 2)
    #expect(try await session.aiRequestOutcomes(feature: .sceneReading).isEmpty)
    #expect(Set(try await session.unreadScenePhotos(tripID: trip.trip.id)) == Set(ids[1...3]))
    #expect(try await session.photoScenes()[ids[0]] == "street")
  }

  @Test func aModelThatStopsAnsweringEndsTheRunInsteadOfMarkingEveryPhoto() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    for index in 0..<7 { _ = try f.photo("p\(index).jpg", camera: "Phone", wallTime: "2026:06:14 10:0\(index):00") }
    let session = try LibrarySession.create(at: f.library, title: "Stalled")
    _ = try await session.reference(folder: f.source, minimumAge: 0)
    let ids = try await session.snapshot().photos.sorted { $0.filename < $1.filename }.map(\.id)
    // One lost answer between good ones does not stop the run; three in a row do.
    let answers = Answers([scene("street"), .answerLost(model: "gemma"), scene("indoor")]
      + Array(repeating: .answerLost(model: "gemma"), count: 4))
    let result = try await session.readPhotoScenesKeepingOutcomes(ids) { _ in await answers.next() }
    #expect(result.stalled && result.read == 2 && result.unanswered == 1 + LibrarySession.lostAnswerLimit)
    #expect(try await session.aiRequestOutcomes(feature: .sceneReading).count == 1 + LibrarySession.lostAnswerLimit)
    // The photo after the stall was never asked and stays unread.
    #expect(try await session.photoScenes()[ids[6]] == nil)
  }

  @Test func trainLinesWithoutASceneReaderMarkNoPhotoAsRead() async throws {
    let f = try ArchiveFixture(); defer { f.clean() }
    _ = try f.photo("a.jpg", camera: "Phone", wallTime: "2026:06:14 09:00:30")   // 00:00:30Z, by the start of the hop
    let library = try LibrarySession.create(at: f.library, title: "Rail without scenes")
    _ = try await library.reference(folder: f.source, minimumAge: 0)
    let photoIDs = try await library.snapshot().photos.map(\.id)
    let gpx = f.root.appendingPathComponent("hop.gpx")
    try Data("<gpx><trk><trkseg><trkpt lat='0' lon='0'><time>2026-06-14T00:00:00Z</time></trkpt><trkpt lat='0' lon='0.03'><time>2026-06-14T00:06:00Z</time></trkpt></trkseg></trk></gpx>".utf8).write(to: gpx)
    let source = try await library.importEvidence(at: gpx)
    let saved = try await library.saveTrip(title: "Rail", start: TripTests.start, end: TripTests.start.addingTimeInterval(3600),
      timeZoneID: "UTC", photoIDs: photoIDs, evidenceSourceIDs: [source.id])
    _ = try await library.analyzeTrip(tripID: saved.trip.id)
    let nodes = (0...8).map { "<node id='\($0 + 1)' lat='0.001' lon='\(-0.002 + Double($0) * 0.0042)'/>" }.joined()
    let refs = (0...8).map { "<nd ref='\($0 + 1)'/>" }.joined()
    let osm = f.root.appendingPathComponent("rail.osm")
    try Data("<osm>\(nodes)<way id='10'>\(refs)<tag k='railway' v='rail'/></way></osm>".utf8).write(to: osm)
    _ = try await library.importNetwork(at: osm, origin: .synthetic, includeTransportWays: true)
    // Reading off: no closure, nothing asked, nothing kept as read.
    _ = try await library.inferRecallRailLines(tripID: saved.trip.id)
    #expect(try await library.photoScenes().isEmpty)
    #expect(try await library.unreadScenePhotos(tripID: saved.trip.id) == photoIDs)
    // The same trip with a reader that gets no answer is what used to blank the photo.
    _ = try await library.inferRecallRailLines(tripID: saved.trip.id) { _ in .notSent }
    #expect(try await library.photoScenes()[photoIDs[0]] == nil)
  }

  @Test func aQuestionThatFailedAfterReachingTheModelCountsAsSent() throws {
    var question = URLRequest(url: LocalPhotoPlaceJudge.endpoint.appending(path: "api/chat")); question.httpMethod = "POST"
    #expect(LocalPhotoPlaceJudge.sent(question, failedWith: URLError(.timedOut)))
    #expect(LocalPhotoPlaceJudge.sent(question, failedWith: URLError(.networkConnectionLost)))
    #expect(!LocalPhotoPlaceJudge.sent(question, failedWith: URLError(.cannotConnectToHost)))
    #expect(!LocalPhotoPlaceJudge.sent(URLRequest(url: LocalPhotoPlaceJudge.endpoint.appending(path: "api/tags")), failedWith: URLError(.timedOut)))
  }

}

private func scene(_ setting: String) -> LocalAIAnswer<LocalAIVerdict> {
  .answered(LocalAIVerdict(choice: setting, choices: [setting], confidence: nil, reason: "", model: "gemma", raw: "{}",
    input: LocalAIInput(task: PhotoSceneContext.task, fields: [], imageCount: 1, choices: [], promptSHA256: ""), readAt: Date()))
}

private actor Answers {
  private var remaining: [LocalAIAnswer<LocalAIVerdict>]
  init(_ answers: [LocalAIAnswer<LocalAIVerdict>]) { remaining = answers }
  func next() -> LocalAIAnswer<LocalAIVerdict> { remaining.isEmpty ? .notSent : remaining.removeFirst() }
}
