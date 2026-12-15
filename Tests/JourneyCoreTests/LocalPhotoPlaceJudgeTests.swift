import Foundation
import Testing

@testable import JourneyCore

struct LocalPhotoPlaceJudgeTests {
  @Test func aReceivedPhotoIsAskedAsAClosedChoiceOfTheTravellersPhotos() async throws {
    let question = SharedPhotoPlaceChooser.question(photo: Data([1]), candidates: [Data([2]), Data([3]), Data([4]), Data([5])])
    #expect(question.images.count == 4 && question.choices.map(\.id) == ["2", "3", "4"])
    #expect(question.prompt.contains("- 3: image 3"))
    #expect(question.prompt.contains("its time and place were lost") && !question.prompt.contains("What the app computed"))
    func choose(_ answer: String) async throws -> SharedPhotoPlaceChooser.Choice? {
      try await SharedPhotoPlaceChooser.choose(photo: Data([1]), candidates: [Data([2]), Data([3])], send: { _, _, _ in (Data(answer.utf8), "m") })
    }
    #expect(try await choose(#"{"choice":"3","confidence":0.8}"#) == .init(index: 1, confidence: 0.8, model: "m"))
    // The bare number the first question asked for is read the same.
    #expect(try await choose(#"{"choice":3,"confidence":0.8}"#) == .init(index: 1, confidence: 0.8, model: "m"))
    #expect(try await choose(#"{"choice":"none","confidence":0.4}"#) == .init(index: nil, confidence: 0.4, model: "m"))
    // A candidate not offered is no answer.
    #expect(try await choose(#"{"choice":"4","confidence":0.9}"#) == nil)
  }

  @Test func photosAreReadByGemma4_12bUnlessTheOwnerPicksAnotherInstalledModel() {
    let installed = ["qwen2.5vl:7b", "gemma3:4b", "gemma4:27b"]
    // No silent substitute: another Gemma size or any vision model is not used on its own.
    #expect(LocalPhotoPlaceJudge.pick(installed: installed, chosen: nil) == nil)
    #expect(LocalPhotoPlaceJudge.pick(installed: installed + ["gemma4:12b"], chosen: nil) == "gemma4:12b")
    #expect(LocalPhotoPlaceJudge.pick(installed: installed + ["gemma4:12b"], chosen: "") == "gemma4:12b")
    // The owner's pick wins when it is installed.
    #expect(LocalPhotoPlaceJudge.pick(installed: installed, chosen: "qwen2.5vl:7b") == "qwen2.5vl:7b")
    // A pick that is no longer installed falls back to the default only.
    #expect(LocalPhotoPlaceJudge.pick(installed: ["gemma4:12b"], chosen: "llava:13b") == "gemma4:12b")
    #expect(LocalPhotoPlaceJudge.pick(installed: installed, chosen: "llava:13b") == nil)
  }
}
