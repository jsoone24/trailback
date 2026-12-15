import Foundation

/// Recognizes printed route pairs or explicitly labeled airport fields. Reading order does not assign direction.
public enum TicketAirportCodes {
    public static func candidates(in lines: [String], known: Set<String>) -> [String] {
        var seen = Set<String>(), result: [String] = []
        func add(_ token: Substring) {
            let code = String(token)
            if known.contains(code), seen.insert(code).inserted { result.append(code) }
        }
        for line in lines.prefix(NativeOCRConfiguration.maximumObservations) where line.utf8.count <= 2048 {
            let s = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let match = s.wholeMatch(of: /^([A-Z]{3})\s*(?:→|->|–|—|•|-)\s*([A-Z]{3})(?:\s*\/\s*[0-9]{2}[A-Za-z]{3}[0-9]{2,4})?$/),
               known.contains(String(match.1)), known.contains(String(match.2)), match.1 != match.2 {
                add(match.1); add(match.2)
            } else if let match = s.wholeMatch(of: /^(?i:FROM|TO|ORIGIN|DESTINATION|출발(?:지| 공항)?|도착(?:지| 공항)?)[\s:：]+([A-Z]{3})$/) {
                add(match.1)
            }
        }
        return result
    }
}
