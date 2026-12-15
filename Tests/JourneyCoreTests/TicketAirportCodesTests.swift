import Testing
@testable import JourneyCore

struct TicketAirportCodesTests {
    let known: Set<String> = ["QAA", "QBB", "QCC", "FOR", "AND"]
    @Test func repeatedPassesConnectionsAndReversedOrder() {
        #expect(TicketAirportCodes.candidates(in: ["QBB • QCC /19NOV26", "QBB - QCC /19NOV26", "QCC → QAA"], known: known) == ["QBB", "QCC", "QAA"])
        #expect(TicketAirportCodes.candidates(in: ["TO: QCC", "출발 공항： QBB"], known: known) == ["QCC", "QBB"])
    }
    @Test func noCodesFromProseNamesDatesOrUnknownPairs() {
        #expect(TicketAirportCodes.candidates(in: ["FOR", "AND", "BOARDING FOR QCC", "PNR: QAA", "GATE QBB", "QAA - XXX", "QAA - QBB/PNR123", "NAME/QAA", "to: qbb", "QAA - QAA", "QAA -> QBB EXTRA"], known: known).isEmpty)
    }
}
