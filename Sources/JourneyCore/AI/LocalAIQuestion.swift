import CryptoKit
import Foundation

/// One answer the app offers the local model. The app computes every choice; the model only picks.
public struct LocalAIChoice: Codable, Equatable, Sendable {
    /// "c1"…"c8" for candidates, or a fixed word ("daylight", "same").
    public let id: String
    public let label: String
    /// Short computed facts shown with the choice.
    public let facts: [String]
    public init(id: String, label: String, facts: [String] = []) { self.id = id; self.label = label; self.facts = facts }

    /// A candidate the app found, before it is offered: its stable key and every name it goes by.
    public struct Candidate: Sendable {
        public let key: String
        public let names: [String]
        public let facts: [String]
        public init(key: String, names: [String], facts: [String] = []) { self.key = key; self.names = names; self.facts = facts }
    }

    /// Candidates as choices "c1"…: one per place (the same key, or a name shared in any language,
    /// is one place), in alphabetical order so the order does not carry the app's own ranking.
    /// Eight at most. Returns the choices and, for each id, the keys it stands for.
    public static func candidates(_ items: [Candidate]) -> (choices: [Self], keys: [String: [String]]) {
        func fold(_ name: String) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .filter { $0.isLetter || $0.isNumber }
        }
        var groups: [(keys: [String], names: [String], facts: [String])] = []
        for item in items {
            let folded = Set(item.names.map(fold).filter { !$0.isEmpty })
            if let at = groups.firstIndex(where: { $0.keys.contains(item.key) || !folded.isDisjoint(with: Set($0.names.map(fold))) }) {
                if !groups[at].keys.contains(item.key) { groups[at].keys.append(item.key) }
                groups[at].names += item.names.filter { !groups[at].names.contains($0) }
                groups[at].facts += item.facts.filter { !groups[at].facts.contains($0) }
            } else { groups.append((keys: [item.key], names: item.names, facts: item.facts)) }
        }
        let sorted = groups.filter { !$0.names.isEmpty }.sorted {
            let a = $0.names[0].lowercased(), b = $1.names[0].lowercased()
            return a != b ? a < b : $0.keys[0] < $1.keys[0]
        }.prefix(8)
        var choices: [Self] = [], keys: [String: [String]] = [:]
        for (offset, group) in sorted.enumerated() {
            let id = "c\(offset + 1)"
            choices.append(.init(id: id, label: group.names.prefix(2).joined(separator: " / "), facts: Array(group.facts.prefix(3))))
            keys[id] = group.keys
        }
        return (choices, keys)
    }
}

/// What was sent with one question, kept with its answer.
public struct LocalAIInput: Codable, Equatable, Sendable {
    public let task: String
    /// The context parts sent (`PhotoContext.Fields.names`); empty when none were.
    public let fields: [String]
    public let imageCount: Int
    /// "id=label" for each choice offered.
    public let choices: [String]
    public let promptSHA256: String
    /// The question's version (`LocalAIQuestion.version`); nil on an answer kept before versions, which is version 1.
    public var version: Int? = nil
    /// One line in Korean, for the photo's details.
    public var summary: String {
        var parts = [imageCount == 0 ? "사진은 보내지 않음(글자만)" : "사진 미리보기 \(imageCount)장"]
        if !fields.isEmpty {
            let words = ["time": "시각", "sun": "해 높이", "position": "위치", "places": "장소 이름", "route": "앞뒤 이동 속도",
                "neighbours": "앞뒤 사진", "neighbourScenes": "앞뒤 사진 장면"]
            parts.append("앱이 계산한 맥락(" + fields.compactMap { words[$0] }.joined(separator: "·") + ")")
        }
        parts.append("\(task) 질문 · 선택지 \(choices.count)개")
        return parts.joined(separator: " · ")
    }
}

/// A closed question to the local model: the app computes the choices and the context, the model
/// picks one choice (or several, or none) and says how sure it is and why in a few words. Every
/// question the app asks the model on this Mac is one of these, built from `PhotoContext`.
public struct LocalAIQuestion: Sendable {
    public let task: String
    /// Raised by a job whenever what it asks changes: an answer kept for an older version stands
    /// until the job asks it again, a few at a time (`LocalAIAsk.staleLimit`).
    public let version: Int
    public let question: String
    /// 1…40, computed by the app. "none" is always allowed besides them.
    public let choices: [LocalAIChoice]
    /// The answer may name several choices (sign phrases).
    public let allowsSeveral: Bool
    public let context: PhotoContext?
    public let fields: PhotoContext.Fields
    /// The photos sent after the first (images 2…), each described against image 1 with `companionFields`;
    /// one without a context is left out of the facts.
    public let companions: [PhotoContext?]
    public let companionFields: PhotoContext.Fields
    /// The photo asked about first, then up to three others; empty for a text-only question.
    public let images: [Data]
    /// What the images are, when the question says it otherwise than "image 1 is the photo asked about".
    public let imageLine: String?
    /// A field the answer gives before its choice, as evidence for it (the object two photos share):
    /// its JSON name and what it holds. Kept with the answer; the choice is still read strictly.
    public struct Evidence: Sendable, Equatable {
        public let name: String, description: String
        public init(name: String, description: String) { self.name = name; self.description = description }
    }
    public let evidence: Evidence?

    public init(task: String, version: Int = 1, question: String, choices: [LocalAIChoice], allowsSeveral: Bool = false,
                context: PhotoContext? = nil, fields: PhotoContext.Fields = [], companions: [PhotoContext?] = [],
                companionFields: PhotoContext.Fields = [], images: [Data] = [], imageLine: String? = nil, evidence: Evidence? = nil) {
        // One line: a line break in the question would end it early in the prompt.
        func line(_ text: String) -> String { String(text.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(600)) }
        self.task = task; self.version = version; self.question = line(question)
        self.choices = Array(choices.prefix(allowsSeveral ? 40 : 8))
        self.allowsSeveral = allowsSeveral; self.context = context; self.fields = context == nil ? [] : fields
        self.images = Array(images.prefix(4))
        self.companions = companionFields.isEmpty ? [] : Array(companions.prefix(max(0, self.images.count - 1)))
        self.companionFields = self.companions.contains { $0 != nil } ? companionFields : []
        self.imageLine = imageLine.map(line); self.evidence = evidence
    }

    /// The computed facts sent, 14 lines at most.
    static let factLines = 14

    /// The prompt: the question, the computed context, every choice and the answer format: 60 lines
    /// at most (one question line, one image line, the facts and their heading, the 40 choices
    /// and their heading, "none" and the format), none longer than 600 characters.
    public var prompt: String {
        var lines = [question]
        if let imageLine { lines.append(imageLine) }
        else if images.count > 1 {
            lines.append("Image 1 is the photo asked about. Images 2 to \(images.count) are the traveller's other photos, in the order described, for comparison only.")
        }
        var facts = context.map { context in fields.isEmpty ? [] : context.lines(fields) } ?? []
        for (offset, other) in companions.enumerated() {
            guard let other, case let text = other.line(against: context, fields: companionFields), !text.isEmpty else { continue }
            facts.append("Image \(offset + 2): \(text).")
        }
        if !facts.isEmpty {
            lines.append("What the app computed from the photos' times and GPS (either can be off):")
            lines += facts.prefix(Self.factLines).map { "- " + $0 }
        }
        lines.append("Choices:")
        for choice in choices {
            let text = ([choice.label] + choice.facts).joined(separator: "; ")
            lines.append("- \(choice.id): \(text.prefix(160))")
        }
        lines.append("- none: none of these")
        let first = evidence.map { "\"\($0.name)\": \($0.description.prefix(160)), " } ?? ""
        lines.append(allowsSeveral
            ? "Answer with JSON only: {\(first)\"choices\": [ids from the list, or an empty list], \"confidence\": number from 0 to 1, \"reason\": at most 20 words}"
            : "Answer with JSON only: {\(first)\"choice\": one id from the list or \"none\", \"confidence\": number from 0 to 1, \"reason\": at most 20 words}")
        return lines.joined(separator: "\n")
    }

    public var inputSummary: LocalAIInput {
        let digest = SHA256.hash(data: Data(prompt.utf8)).map { String(format: "%02x", $0) }.joined()
        var input = LocalAIInput(task: task, fields: fields.union(companionFields).names, imageCount: images.count,
            choices: choices.map { "\($0.id)=\($0.label.prefix(80))" }, promptSHA256: digest)
        input.version = version
        return input
    }
}

/// The model's pick, kept with what was asked. `choice` nil is "none".
public struct LocalAIVerdict: Codable, Equatable, Sendable {
    public let choice: String?
    /// Every id named, for a question that allows several; else `choice` alone.
    public let choices: [String]
    /// As the model said it, from 0 to 1. Stored, never used as a threshold: it was uncalibrated in every test.
    public let confidence: Double?
    public let reason: String
    public let model: String
    public let raw: String
    public let input: LocalAIInput
    public let readAt: Date
    /// The evidence field the question asked for (`LocalAIQuestion.evidence`), as written, when given.
    public var evidence: String? = nil
}

/// Sends a prompt with images (photo files) and a token limit; returns the answer text and the model's name.
public typealias LocalAITransport = @Sendable (String, [Data], Int) async throws -> (Data, String)

/// Asks one question of the local model; `.notSent` when nothing went (switch off, no model).
public typealias LocalAIAsker = @Sendable (LocalAIQuestion) async -> LocalAIAnswer<LocalAIVerdict>

public enum LocalAIAsk {
    /// Answers kept for an older version of a question that one run of a job asks again, after the
    /// photos never asked: the rest keep their old answer until a later run.
    public static let staleLimit = 12

    /// Asks through `send` (or this Mac's model, `model`) only while `feature` is on in `defaults`: turned
    /// off mid-run, the rest is not sent and nothing is kept, so it is asked another time.
    public static func whileOn(_ feature: LocalAIFeature = .sceneReading, defaults: UserDefaults = .standard, model: String? = nil,
        send: LocalAITransport? = nil) -> LocalAIAsker {
        nonisolated(unsafe) let defaults = defaults
        return { question in
            guard feature.isOn(defaults) else { return .notSent }
            return (try? await choose(question, model: model, send: send)) ?? .notSent
        }
    }

    /// The model on this Mac through Ollama on 127.0.0.1 (`LocalPhotoPlaceJudge`): `model`, or the
    /// owner's pick, or gemma4:12b. With no image the question goes as text only.
    public static func ollama(model: String? = nil) -> LocalAITransport {
        { text, images, tokens in try await LocalPhotoPlaceJudge.chat(text, images: images, maximumTokens: tokens, model: model) }
    }

    /// Asks `question` and reads the pick. An id that is not offered (any of them, for a question that
    /// allows several) makes the answer `.invalid`, so the model cannot bring in a place of its own.
    /// Only cancellation is thrown.
    public static func choose(_ question: LocalAIQuestion, model: String? = nil, send: LocalAITransport? = nil) async throws -> LocalAIAnswer<LocalAIVerdict> {
        guard !question.choices.isEmpty else { return .notSent }
        let transport = send ?? ollama(model: model)
        let prompt = question.prompt, images = question.images, input = question.inputSummary
        return try await LocalPhotoPlaceJudge.outcome { try await transport(prompt, images, question.allowsSeveral ? 200 : 100) } read: {
            read($0, model: $1, question: question, input: input)
        }
    }

    static func read(_ content: Data, model: String, question: LocalAIQuestion, input: LocalAIInput, at time: Date = Date()) -> LocalAIVerdict? {
        struct Answer: Decodable {
            /// An id as written: a string, or a whole number for a numbered choice ("3" given as 3).
            struct ID: Decodable {
                let text: String
                init(from decoder: Decoder) throws {
                    let value = try decoder.singleValueContainer()
                    if let text = try? value.decode(String.self) { self.text = text; return }
                    let number = try value.decode(Double.self)
                    guard number.isFinite, number == number.rounded(), abs(number) < 1_000_000 else {
                        throw DecodingError.dataCorruptedError(in: value, debugDescription: "not an id")
                    }
                    text = String(Int(number))
                }
            }
            let choice: ID?; let choices: [ID]?; let confidence: Double?; let reason: String?
        }
        guard let decoded = try? JSONDecoder().decode(Answer.self, from: content) else { return nil }
        let answer = (choice: decoded.choice?.text, choices: decoded.choices?.map(\.text), confidence: decoded.confidence, reason: decoded.reason)
        let evidence = question.evidence.flatMap { field in
            (try? JSONSerialization.jsonObject(with: content) as? [String: Any])?[field.name] as? String
        }.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)) }
        let offered = Set(question.choices.map(\.id))
        func clean(_ id: String) -> String { id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let ids = Set(offered.map { $0.lowercased() })
        let original = Dictionary(offered.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var picked: [String] = []
        if question.allowsSeveral {
            guard let named = answer.choices ?? answer.choice.map({ [$0] }) else { return nil }
            let words = named.map(clean).filter { $0 != "none" && !$0.isEmpty }
            picked = words.compactMap { original[$0] }
            // Any id the model made up makes the answer unreadable, as for a single choice.
            if picked.count != words.count { return nil }
            var seen = Set<String>(); picked = picked.filter { seen.insert($0).inserted }
        } else {
            guard let named = answer.choice.map(clean) else { return nil }
            if named != "none" {
                guard ids.contains(named), let id = original[named] else { return nil }
                picked = [id]
            }
        }
        let reason = (answer.reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").prefix(20).joined(separator: " ")
        return LocalAIVerdict(choice: question.allowsSeveral ? picked.first : picked.first, choices: picked,
            confidence: answer.confidence.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }, reason: String(reason.prefix(240)),
            model: model, raw: String(decoding: content.prefix(2_000), as: UTF8.self), input: input, readAt: time, evidence: evidence)
    }
}

/// One kept answer of the local model for a task about some photos: what was sent, what came back
/// and what the app read from it. Answers lost or unreadable are kept too, so they are not sent again on their own.
public struct LocalAIReading: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case answered, invalidAnswer, resultUnconfirmed }
    /// `id(task:photoIDs:)`, or `attemptID` for an ask that did not answer while an answer was held.
    public internal(set) var id: UUID
    public let task: String
    public let photoIDs: [UUID]
    public let status: Status
    public let verdict: LocalAIVerdict?
    public let model: String
    public let raw: String
    public let input: LocalAIInput
    public let readAt: Date

    /// The version of the question it answered (1 before versions were kept).
    public var version: Int { input.version ?? 1 }

    /// The same for the same task and photos, so a new reading replaces the old one.
    static func id(task: String, photoIDs: [UUID]) -> UUID {
        (try? PhotoEvidenceIdentifier.make("local-ai-v1:\(task):" + photoIDs.map(\.uuidString).joined(separator: ","))) ?? UUID()
    }
    /// Where an ask whose answer was lost or unreadable is kept while an earlier answer for the same task
    /// and photos stands: it says the question was asked, and never takes that answer's place.
    static func attemptID(task: String, photoIDs: [UUID]) -> UUID {
        (try? PhotoEvidenceIdentifier.make("local-ai-attempt-v1:\(task):" + photoIDs.map(\.uuidString).joined(separator: ","))) ?? UUID()
    }

    /// The reading an answer makes; nil when nothing was sent.
    public init?(_ answer: LocalAIAnswer<LocalAIVerdict>, task: String, photoIDs: [UUID], input: LocalAIInput, at time: Date = Date()) {
        let status: Status, verdict: LocalAIVerdict?, model: String, raw: String
        switch answer {
        case .notSent: return nil
        case .answered(let value): status = .answered; verdict = value; model = value.model; raw = value.raw
        case .answerLost(let name): status = .resultUnconfirmed; verdict = nil; model = name; raw = ""
        case .invalid(let text, let name): status = .invalidAnswer; verdict = nil; model = name; raw = String(text.prefix(2_000))
        }
        id = Self.id(task: task, photoIDs: photoIDs)
        self.task = task; self.photoIDs = photoIDs; self.status = status; self.verdict = verdict
        self.model = model; self.raw = raw; self.input = input; readAt = time
    }
}

extension LibrarySession {
    static let localAIReadingKind = "localAIReading"

    /// The kept readings of `task`, latest per photos: an answer, and beside it, when asking again under a
    /// newer version lost the answer or could not read it, that attempt (its own id, no verdict).
    public func localAIReadings(task: String, photoIDs: Set<UUID>? = nil) throws -> [LocalAIReading] {
        try database.entities(Self.localAIReadingKind, as: LocalAIReading.self).filter { reading in
            reading.task == task && (photoIDs.map { ids in reading.photoIDs.contains(where: ids.contains) } ?? true)
        }
    }

    /// Keeps `reading` in place of the one before for its task and photos. An answer that did not come
    /// (lost, unreadable) never replaces one that did: it is kept beside it as an attempt, so the earlier
    /// answer still counts and the photos are not asked again on their own. An answer clears the attempt.
    public func recordLocalAIReading(_ reading: LocalAIReading) throws {
        let attempt = LocalAIReading.attemptID(task: reading.task, photoIDs: reading.photoIDs)
        var kept = reading
        if reading.status != .answered,
           let held = try database.rows("SELECT payload FROM entities WHERE kind=? AND id=?", [.text(Self.localAIReadingKind), .text(reading.id.uuidString)])
            .first.flatMap({ try? JSONDecoder().decode(LocalAIReading.self, from: $0) }), held.status == .answered {
            kept.id = attempt
        } else {
            try database.execute("DELETE FROM entities WHERE kind=? AND id=?", [.text(Self.localAIReadingKind), .text(attempt.uuidString)])
        }
        try database.execute("DELETE FROM entities WHERE kind=? AND id=?", [.text(Self.localAIReadingKind), .text(kept.id.uuidString)])
        try database.insert(kept, id: kept.id, kind: Self.localAIReadingKind)
    }

    /// Each photo's camera as "folder:model", the way 시간 고치기 groups a camera's photos.
    public func cameraKeys(ids: Set<UUID>) throws -> [UUID: String] {
        var keys: [UUID: String] = [:]
        for photo in try database.photos() where ids.contains(photo.id) { keys[photo.id] = "\(photo.sourceID.uuidString):\(photo.metadata.camera ?? "")" }
        return keys
    }
}
