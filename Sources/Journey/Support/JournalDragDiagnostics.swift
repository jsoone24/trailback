import AppKit
import JourneyCore
import OSLog
import UniformTypeIdentifiers

enum JournalDragDiagnostics {
    private static let logger = Logger(subsystem: AppIdentity.logSubsystem, category: "notebook-drag")

    static func provider(_ payload: String, kind: String) -> NSItemProvider {
        logger.debug("Drag started: \(kind, privacy: .public)")
        dragged = payload.hasPrefix("journey-cell:") ? .block : .photos(payload.split(separator: ",").count)
        draggedPhotoIDs = payload.hasPrefix("journey-photos:")
            ? payload.dropFirst("journey-photos:".count).split(separator: ",").compactMap { UUID(uuidString: String($0)) } : []
        // Journey's own type, offered to this app only: nothing lands in another app, and no text from
        // another app is taken for a photo or a piece of the record.
        let provider = NSItemProvider()
        let data = Data(payload.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.journeyItineraryItem.identifier, visibility: .ownProcess) { done in
            done(data, nil); return nil
        }
        return provider
    }
    /// The photos the drag under way carries, so a day can say it would take them in.
    nonisolated(unsafe) private(set) static var draggedPhotoIDs: [UUID] = []

    /// What the drag under way carries, noted when it starts, so the place it is held over can say
    /// what letting go there would do.
    enum Dragged { case photos(Int), block }
    enum DropTarget { case between, block(String), itinerary }
    nonisolated(unsafe) private static var dragged: Dragged?
    static func preview(_ target: DropTarget) -> String {
        switch (dragged, target) {
        case (.block?, .between): String(localized: "여기로 옮기기")
        case (.block?, .block): String(localized: "이 자리로 옮기기")
        case (.block?, .itinerary): String(localized: "사진 묶음 사이의 줄에 놓기")
        // Photos land in the gaps, each of which says what letting go there does.
        case (.photos?, _): String(localized: "사이의 + 자리에 놓으세요")
        case (nil, _): String(localized: "여기에 놓기")
        }
    }

    static func target(_ kind: String, entered: Bool) {
        if entered { logger.debug("Drop target entered: \(kind, privacy: .public)") }
    }

    static func result(accepted: Bool) {
        logger.debug("Drop processed: \(accepted, privacy: .public)")
    }
}
