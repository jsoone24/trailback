import Foundation

/// A recognizer's candidate and normalized lower-left-origin image bounds, never sensor-observed text.
public struct NativeOCRObservation: Identifiable, Codable, Equatable, Sendable {
    public var id: Int { order }
    public let order: Int
    public let text: String
    public let confidence: Double
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(order: Int, text: String, confidence: Double, x: Double, y: Double, width: Double, height: Double) throws {
        guard (0..<NativeOCRConfiguration.maximumObservations).contains(order), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.count <= 512, confidence.isFinite, (0...1).contains(confidence),
              [x, y, width, height].allSatisfy(\.isFinite), x >= 0, y >= 0, width > 0, height > 0, x + width <= 1, y + height <= 1,
              text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || "\n\r\t".unicodeScalars.contains($0) }) else { throw NativeOCRError.invalidInput }
        self.order = order; self.text = text; self.confidence = confidence
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    private enum CodingKeys: String, CodingKey { case order, text, confidence, x, y, width, height }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(order: values.decode(Int.self, forKey: .order), text: values.decode(String.self, forKey: .text),
            confidence: values.decode(Double.self, forKey: .confidence), x: values.decode(Double.self, forKey: .x), y: values.decode(Double.self, forKey: .y),
            width: values.decode(Double.self, forKey: .width), height: values.decode(Double.self, forKey: .height))
    }

    func isAdjacent(to other: Self) -> Bool {
        let h = max(height, other.height)
        let horizontalOverlap = min(x + width, other.x + other.width) - max(x, other.x)
        let verticalOverlap = min(y + height, other.y + other.height) - max(y, other.y)
        let verticalGap = max(0, max(y, other.y) - min(y + height, other.y + other.height))
        let horizontalGap = max(0, max(x, other.x) - min(x + width, other.x + other.width))
        return (horizontalOverlap >= min(width, other.width) * 0.5 && verticalGap <= h * 1.5) ||
            (verticalOverlap >= min(height, other.height) * 0.5 && horizontalGap <= h * 2)
    }
}
