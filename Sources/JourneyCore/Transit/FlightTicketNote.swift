import Foundation

/// Facts transcribed from a ticket. The local schedule is printed civil time,
/// not a takeoff instant or input to route and photo-position calculation.
public struct FlightTicketFacts: Codable, Equatable, Sendable {
    public let origin: String
    public let destination: String
    public let flightNumber: String?
    public let scheduledDepartureLocal: String?
    public let gate: String?

    /// Compare literal gate markings only. Identical text is not evidence of the
    /// same airport, flight, boarding bridge, or actual boarding.
    public func sharesGateMarking(with label: String?) -> Bool {
        guard let gate, var value = label?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !value.isEmpty else { return false }
        for prefix in ["GATE ", "게이트 ", "탑승구 "] where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return value == gate
    }

    public init?(origin: String, destination: String, flightNumber: String = "",
                 scheduledDepartureLocal: String = "", gate: String = "") {
        func normalized(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        func airport(_ code: String) -> Bool { code.utf8.count == 3 && code.utf8.allSatisfy { (65...90).contains($0) } }
        func code(_ value: String, limit: Int) -> Bool {
            value.utf8.count <= limit && value.utf8.allSatisfy { (65...90).contains($0) || (48...57).contains($0) || $0 == 45 }
        }
        let origin = normalized(origin), destination = normalized(destination)
        let flightNumber = normalized(flightNumber), gate = normalized(gate)
        let local = scheduledDepartureLocal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard airport(origin), airport(destination), origin != destination, code(flightNumber, limit: 12),
              code(gate, limit: 8) else { return nil }
        if !local.isEmpty {
            // GMT is only a stable calendar for validating the literal fields.
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = .gmt
            formatter.dateFormat = "yyyy-MM-dd HH:mm"
            guard local.utf8.count == 16, let date = formatter.date(from: local),
                  formatter.string(from: date) == local else { return nil }
        }
        self.origin = origin; self.destination = destination
        self.flightNumber = flightNumber.isEmpty ? nil : flightNumber
        self.gate = gate.isEmpty ? nil : gate
        self.scheduledDepartureLocal = local.isEmpty ? nil : local
    }
}

public struct FlightTicketNote: Identifiable, Codable, Sendable {
    public let id: UUID
    public let tripID: UUID
    public let photoID: UUID
    public let photoFingerprint: FileFingerprint
    public let photoDigest: String?
    public let facts: FlightTicketFacts
    public let createdAt: Date
    public let supersedesID: UUID?

    public func refersTo(_ photo: PhotoRecord) -> Bool {
        photo.id == photoID && photo.fingerprint == photoFingerprint && photo.contentDigest == photoDigest
    }
}
