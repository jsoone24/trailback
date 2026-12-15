import Foundation

struct FlightImportDraft: Identifiable {
    let id = UUID()
    let file: URL
    let tripID: UUID
    let start: Date
    let end: Date
}
