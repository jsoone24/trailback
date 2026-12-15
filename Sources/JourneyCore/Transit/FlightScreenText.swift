import Foundation

/// What an in-flight screen photographed in the cabin says about the flight's clock: the local time
/// at a named place (the destination, as a rule), the time left to the destination and the estimated
/// arrival, read from the text on the screen (`NativeOCRRecognizer`, on this Mac). Labels are matched
/// by wording that seat-back and overhead screens use in English and Korean; no place names are known
/// to the app: a local time counts only where a zone the trip computed agrees with it.
public struct FlightScreenText: Codable, Equatable, Sendable {
    /// Local times of day (seconds after midnight) the screen shows for a place other than the origin.
    public var localTimes: [Double] = []
    /// The time left to the destination, in seconds.
    public var remaining: Double?
    /// The estimated arrival, as a local time of day.
    public var arrivalLocalTime: Double?
    /// Altitude, ground speed, distance flown or the outside temperature: a screen of a flight under way.
    public var inFlight = false

    /// The time left to landing: as shown, or the arrival less the local time when both are shown.
    public var secondsToLanding: Double? {
        if let remaining { return remaining }
        guard let arrival = arrivalLocalTime, localTimes.count == 1 else { return nil }
        let left = (arrival - localTimes[0] + 86_400).truncatingRemainder(dividingBy: 86_400)
        return left <= 18 * 3600 ? left : nil
    }

    /// The revision of `read`: a reading kept by another is read again from its lines.
    public static let parserVersion = 2

    /// What the screen says beside the clock of the photo it is in, which showed `wall` (seconds since
    /// 1970 read as UTC): a local time within `tolerance` of that clock is the clock's own zone (the
    /// origin's, as a rule), which says nothing the clock does not, and no time left is made from it.
    public func beside(wall: Double?, tolerance: Double = 600) -> FlightScreenText {
        guard let wall else { return self }
        let clock = wall.truncatingRemainder(dividingBy: 86_400) + (wall < 0 ? 86_400 : 0)
        var result = self
        result.localTimes = localTimes.filter { local in
            let apart = abs(local - clock).truncatingRemainder(dividingBy: 86_400)
            return min(apart, 86_400 - apart) > tolerance
        }
        if result.localTimes.isEmpty, let arrival = arrivalLocalTime, let remaining {
            result.localTimes = [(arrival - remaining + 86_400).truncatingRemainder(dividingBy: 86_400)]
        }
        return result
    }

    /// One recognised line, with its box in the image (0…1, origin at the bottom left).
    public struct Line: Sendable {
        public let text: String
        public let x: Double, y: Double, width: Double, height: Double
        public init(text: String, x: Double = 0, y: Double = 0, width: Double = 0, height: Double = 0) {
            self.text = text; self.x = x; self.y = y; self.width = width; self.height = height
        }
    }

    enum Label { case localTime, remaining, arrival }

    /// Wording, folded to lower case, that names each value. Every wording is looked for as written
    /// before any is looked for misread; of those found as written, the first wins.
    static let labels: [(Label, [String])] = [
        (.remaining, ["time to destination", "time remaining", "remaining time", "time to go", "time to ", "남은 시간", "남은시간", "도착까지"]),
        (.arrival, ["estimated time of arrival", "estimated arrival", "expected arrival", "arrival time", "eta", "도착 예정", "도착예정"]),
        (.localTime, ["local time at destination", "destination local time", "time at destination", "local time in", "local time at",
                      "local time", "현지 시각", "현지시각", "현지 시간", "현지시간", "도착지 시각", "도착지 시간"]),
    ]
    /// The origin's clock, which says nothing the photo's own clock does not.
    static let originWords = ["origin", "departure", "출발"]
    /// Words of a flight under way that seat-back screens show. One alone is any sign (a summit's
    /// altitude, a car's distance to go): a screen needs two such words or values.
    static let flightWords = ["altitude", "ground speed", "groundspeed", "outside air", "outside temperature", "distance travel",
                              "distance to destination", "distance flown", "distance from departure", "head wind", "headwind",
                              "tail wind", "tailwind", "heading", "고도", "대지 속도", "지상 속도", "외부 온도", "바깥 기온", "비행 거리",
                              "비행한 거리", "남은 거리", "도착지까지 거리", "도착지까지의 거리", "도착지까지 소요 시간", "도착지 현재 시각",
                              "예상 도착 시각", "예정 도착 시간", "도착 예정 시간"]

    /// Whether `marker` stands in `text`: a short one only as a word of its own ("고도" is not "천년고도"),
    /// a Korean one however the recognizer spaced it.
    static func shows(_ marker: String, in text: String) -> Bool {
        if marker.count <= 5 { return word(in: text, marker) != nil }
        if marker.allSatisfy(\.isASCII) { return text.contains(marker) }
        return text.filter { !$0.isWhitespace }.contains(marker.filter { !$0.isWhitespace })
    }

    /// What the screen in a photo says, or nil when it shows no in-flight screen.
    public static func read(_ lines: [Line]) -> FlightScreenText? {
        var result = FlightScreenText()
        let folded = lines.map { $0.text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")) }
        var markers = Set<String>(), values = 0
        for (index, text) in folded.enumerated() {
            for marker in flightWords where shows(marker, in: text) { markers.insert(marker) }
            guard let (label, word, range) = label(in: text) else { continue }
            // The value: after the label on its line, or on the nearest line to its right on the same row.
            let tail = String(text[range.upperBound...])
            let value = label == .remaining ? duration(in: tail) ?? duration(in: rowValue(index, lines, folded) ?? "")
                : timeOfDay(in: tail) ?? timeOfDay(in: rowValue(index, lines, folded) ?? "")
            guard let value else { continue }
            values += 1
            switch label {
            case .remaining: result.remaining = result.remaining ?? value
            case .arrival: result.arrivalLocalTime = result.arrivalLocalTime ?? value
            case .localTime:
                if !originWords.contains(where: text.contains), word != "local time" || !text.contains("origin"),
                   !result.localTimes.contains(value) { result.localTimes.append(value) }
            }
        }
        if result.localTimes.isEmpty, let arrival = result.arrivalLocalTime, let remaining = result.remaining {
            result.localTimes = [(arrival - remaining + 86_400).truncatingRemainder(dividingBy: 86_400)]
        }
        result.inFlight = !markers.isEmpty
        // One word or one value alone is any sign; a time alone, without a word of a flight under way, any clock.
        guard markers.count + values >= 2, result.inFlight || result.remaining != nil || result.arrivalLocalTime != nil else { return nil }
        return result
    }

    /// Where `phrase` stands in `text` as a word of its own: no letter right before or after it.
    static func word(in text: String, _ phrase: String) -> Range<String.Index>? {
        var from = text.startIndex
        let core = phrase.trimmingCharacters(in: .whitespaces)
        while from < text.endIndex, let range = text.range(of: core, range: from..<text.endIndex) {
            let before = range.lowerBound == text.startIndex ? " " : text[text.index(before: range.lowerBound)]
            let after = range.upperBound == text.endIndex ? " " : text[range.upperBound]
            if !before.isLetter, !after.isLetter { return range }
            from = text.index(after: range.lowerBound)
        }
        return nil
    }

    /// The label a line starts a value with. Every wording as written first ("time at destination" is
    /// no misread "time to destination"), then misread ones, so a line that shows one label is never
    /// read as another a letter or two away.
    static func label(in text: String) -> (Label, String, Range<String.Index>)? {
        for (label, words) in labels {
            for phrase in words {
                // Latin wordings only as words of their own ("eta" is not "beta").
                let range = phrase.allSatisfy(\.isASCII) ? word(in: text, phrase) : text.range(of: phrase)
                if let range { return (label, phrase, range) }
            }
        }
        for (label, words) in labels {
            for phrase in words { if let range = misread(phrase, in: text) { return (label, phrase, range) } }
        }
        return nil
    }

    /// `phrase` read with a few letters wrong ("estmated time of artial"): words in a row whose letters
    /// differ from it in at most one place in six. Only phrases of ten letters or more, and the short
    /// words that tell labels apart ("to", "at", "of", "in") exactly as written.
    static func misread(_ phrase: String, in text: String) -> Range<String.Index>? {
        let target = Array(phrase.trimmingCharacters(in: .whitespaces))
        guard target.count >= 10, target.allSatisfy({ $0.isASCII }) else { return nil }
        let count = phrase.split(separator: " ").count
        var words: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            guard let start = text[index...].firstIndex(where: { !$0.isWhitespace }) else { break }
            let end = text[start...].firstIndex(where: \.isWhitespace) ?? text.endIndex
            words.append(start..<end); index = end
        }
        guard words.count >= count else { return nil }
        for first in 0...(words.count - count) {
            let range = words[first].lowerBound..<words[first + count - 1].upperBound
            let found = text[range].split(separator: " ", omittingEmptySubsequences: true)
            let wanted = target.split(separator: " ", omittingEmptySubsequences: true)
            guard found.count == wanted.count, zip(found, wanted).allSatisfy({ $1.count > 3 || String($0) == String($1) }) else { continue }
            let window = Array(found.joined(separator: " "))
            if editDistance(window, target) * 6 <= target.count { return range }
        }
        return nil
    }

    static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty else { return b.count }
        var row = Array(0...b.count)
        for i in 1...a.count {
            var previous = row[0]; row[0] = i
            for j in stride(from: 1, through: b.count, by: 1) {
                let saved = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, previous + (a[i - 1] == b[j - 1] ? 0 : 1))
                previous = saved
            }
        }
        return row[b.count]
    }

    /// The text of the nearest line on the same row, to the right of line `index`.
    static func rowValue(_ index: Int, _ lines: [Line], _ folded: [String]) -> String? {
        let label = lines[index]
        guard label.height > 0 else { return index + 1 < folded.count ? folded[index + 1] : nil }
        let middle = label.y + label.height / 2
        let candidates = lines.indices.filter { other in
            other != index && lines[other].x >= label.x + label.width * 0.5
                && abs(lines[other].y + lines[other].height / 2 - middle) <= max(label.height, lines[other].height) * 0.6
        }
        return candidates.min { lines[$0].x < lines[$1].x }.map { folded[$0] }
    }

    /// A recorded wall-clock time ("yyyy:MM:dd HH:mm:ss") read as if it were UTC.
    static func wallClock(_ text: String?) -> Date? {
        guard let text, text.count >= 19 else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = .gmt; formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: String(text.prefix(19)))
    }

    /// A time of day: "5:23 am", "05:23", "17:23", "5.23 p.m.", "오후 5:23". Seconds after midnight.
    static func timeOfDay(in text: String) -> Double? {
        let pattern = #"(오전|오후)?\s*(\d{1,2})\s*[:.]\s*(\d{2})(?!\d)\s*(a\.?\s?m\.?|p\.?\s?m\.?)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ number: Int) -> String? { Range(match.range(at: number), in: text).map { String(text[$0]) } }
        guard var hour = group(2).flatMap({ Int($0) }), let minute = group(3).flatMap({ Int($0) }), minute < 60 else { return nil }
        let marker = (group(4) ?? group(1))?.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: " ", with: "")
        if let marker {
            guard (1...12).contains(hour) else { return nil }
            let afternoon = marker.hasPrefix("p") || marker == "오후"
            hour = hour % 12 + (afternoon ? 12 : 0)
        }
        guard hour < 24 else { return nil }
        return Double(hour * 3600 + minute * 60)
    }

    /// A length of time: "2:06", "2h 06m", "2 hr 6 min", "2시간 6분", "45 min". Seconds.
    static func duration(in text: String) -> Double? {
        // Hours and minutes with the colon lost ("206") count too: the label says what the number is.
        let patterns = [#"(\d{1,2})\s*(?:h|hr|hrs|hour|hours|시간)\s*(\d{1,2})\s*(?:m|min|mins|minutes|분)?"#,
                        #"(\d{1,2})\s*[:.]\s*(\d{2})(?!\d)"#, #"()(\d{1,3})\s*(?:m|min|mins|minutes|분)\b"#, #"^\s*(\d{1,2})(\d{2})\s*$"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { continue }
            func number(_ index: Int) -> Int? { Range(match.range(at: index), in: text).flatMap { Int(text[$0]) } }
            let hours = number(1) ?? 0
            guard let minutes = number(2), hours < 24, minutes < 60 || hours == 0 else { continue }
            return Double(hours * 3600 + minutes * 60)
        }
        return nil
    }
}
