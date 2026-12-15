import CoreTransferable
import UniformTypeIdentifiers

extension UTType {
    /// Photos or a piece of a day's record dragged inside the itinerary. Journey's own type, so text
    /// dragged in from another app is never taken for one.
    static let journeyItineraryItem = UTType(exportedAs: "com.trailback.itinerary-item")
}

/// What an itinerary drag carries: "journey-photos:" and photo ids, or "journey-cell:" and a cell id.
struct JournalDragPayload: Transferable {
    let text: String
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .journeyItineraryItem) { Data($0.text.utf8) } importing: { JournalDragPayload(text: String(decoding: $0, as: UTF8.self)) }
    }
}
