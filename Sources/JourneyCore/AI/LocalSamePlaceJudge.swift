import Foundation

/// Asks the vision model on this Mac whether two of the traveller's photos were taken at the same
/// place, for a pair the visual feature leaves unsure (`PhotoSamePlace`). The question is closed (same,
/// different or unsure with a confidence); nothing leaves the Mac (Ollama on 127.0.0.1 only).
public enum LocalSamePlaceJudge {
    public static let task = "same.place"
    /// 2: a closed `LocalAIQuestion` (the shared object asked for first). Raised whenever the question changes.
    public static let version = 2
    /// The question's identity, kept with each answer (`PhotoSamePlaceRecord.promptID`).
    public static let promptID = "v\(version)"
    /// Answers to these earlier questions still count until their pair is asked again (`samePlaceRecords`).
    static let earlierPromptIDs: Set<String> = ["sha256:e61a5b3146a9"]
    /// No context is sent. Positions are what the answer is set against; and with when each photo was
    /// taken ("image 2: taken 2 min after image 1"), the model tended to call lookalike views a kilometre
    /// or more apart (from a moving car or plane) the same place. The context stays possible for another model.
    public static let fields: PhotoContext.Fields = []
    public static let companionFields: PhotoContext.Fields = []

    /// One answer: the pair's verdict, the model's name, its answer as written and its confidence.
    public struct Answer: Equatable, Sendable {
        public let same: PhotoSamePlace.Answer
        public let confidence: Double?
        public let model: String
        public let raw: String
        public init(same: PhotoSamePlace.Answer, confidence: Double?, model: String, raw: String) {
            self.same = same; self.confidence = confidence; self.model = model; self.raw = raw
        }
    }

    static let choices = [
        LocalAIChoice(id: "same", label: "same place: the object named appears in both images"),
        LocalAIChoice(id: "different", label: "different places"),
        LocalAIChoice(id: "unsure", label: "cannot tell"),
    ]

    /// The model must name an object both photos show: asked only whether two photos are of one
    /// place, the model said yes to lookalike landmarks kilometres apart; asked for the shared object,
    /// it mostly did not.
    public static func question(_ a: Data, _ b: Data, contexts: (PhotoContext?, PhotoContext?) = (nil, nil),
        fields: PhotoContext.Fields = fields, companionFields: PhotoContext.Fields = companionFields) -> LocalAIQuestion {
        .init(task: task, version: version,
            question: "Compare image 1 and image 2. Name one specific object that appears in both images"
                + " (the same sign, the same piece of furniture, the same building facade, the same rock formation), not just the same kind of thing."
                + " If there is such an object, the photos were taken at the same place."
                + " Two different train stations, two different arches or two different restaurants are different places.",
            choices: choices, context: contexts.0, fields: fields, companions: [contexts.1], companionFields: companionFields,
            images: [a, b], imageLine: "Image 1 and image 2 are two of the traveller's photos.",
            evidence: .init(name: "object", description: "one specific object that appears in both images, or \"none\""))
    }

    /// The verdict a pick makes. A "same" that names no object both photos show is no evidence: it counts as unsure.
    public static func answer(_ verdict: LocalAIVerdict) -> Answer {
        let object = (verdict.evidence ?? "").lowercased()
        let named = object.filter(\.isLetter).count >= 3 && !["none", "null", "n/a", "nothing"].contains(object)
        let same: PhotoSamePlace.Answer = switch verdict.choice {
        case "same": named ? .same : .unsure
        case "different": .different
        default: .unsure
        }
        return Answer(same: same, confidence: verdict.confidence, model: verdict.model, raw: verdict.raw)
    }

    /// The question's answer as `LibrarySession.recordSamePlace` keeps it.
    public static func outcome(_ answer: LocalAIAnswer<LocalAIVerdict>) -> LocalAIAnswer<Answer> {
        switch answer {
        case .notSent: .notSent
        case .answered(let verdict): .answered(self.answer(verdict))
        case .answerLost(let model): .answerLost(model: model)
        case .invalid(let raw, let model): .invalid(raw: raw, model: model)
        }
    }
}
