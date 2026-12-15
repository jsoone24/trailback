import Foundation

/// What the local model picked out of a photo's recognised text as the name of the place it shows.
/// It only chooses lines that are already there; where they are is found in the offline place store.
public struct SignPhrasePick: Codable, Equatable, Sendable {
    public struct Phrase: Codable, Equatable, Sendable {
        public let text: String
        /// hotel, restaurant, shop, station, airport, landmark, city or other: as the model said it
        /// (answers before version 2), or "hotel" for a line that names a lodging, else "other".
        public let kind: String
    }
    public let phrases: [Phrase]
    public let model: String
    /// The model's answer exactly as it came.
    public let answer: String
    /// How sure the model said it was, from 0 to 1, when it said. Never computed by the app.
    public let confidence: Double?
}

public enum LocalSignPhrasePicker {
    public static let task = "sign.place"
    /// 2: a closed question over the recognised lines, with the photo's context. Raised whenever the
    /// question changes, so a kept answer says which question it answered.
    public static let promptVersion = 2
    /// The photo's position is the one in doubt: the context gives where the photos around it put it.
    public static let fields: PhotoContext.Fields = [.time, .position, .places, .route, .neighbours]

    /// The lines as they go into the question: the first 40 different ones, each cut at 120 characters.
    public static func sentLines(_ lines: [String]) -> [String] {
        var seen = Set<String>()
        return lines.map { String($0.prefix(120)) }.filter { seen.insert($0).inserted }.prefix(40).map { $0 }
    }

    /// The question about `lines` (text only: the photo is not sent), with the photo's context when there is one.
    public static func question(lines: [String], context: PhotoContext? = nil, fields: PhotoContext.Fields = fields) -> LocalAIQuestion {
        let choices = sentLines(lines).enumerated().map { LocalAIChoice(id: "\($0.offset + 1)", label: $0.element) }
        return .init(task: task, version: promptVersion,
            question: "These lines were read by text recognition from one travel photo; the reading can be noisy. Which of them name the place where the photo was taken:"
                + " a hotel, restaurant, shop, station, airport, landmark, or a hashtag such as #inCityName? Leave out road directions, prices, opening hours, menus and adverts for other places."
                + " Choose every line that does, or none.",
            choices: choices, allowsSeveral: true, context: context, fields: fields)
    }

    /// The lines a pick names, in the order chosen.
    public static func pick(_ verdict: LocalAIVerdict, question: LocalAIQuestion) -> SignPhrasePick {
        let labels = Dictionary(question.choices.map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        let phrases = verdict.choices.compactMap { labels[$0] }.prefix(6).map {
            SignPhrasePick.Phrase(text: $0, kind: SignPlaceText.isLodging($0) ? "hotel" : "other")
        }
        return .init(phrases: Array(phrases), model: verdict.model, answer: verdict.raw, confidence: verdict.confidence)
    }
}
