import Foundation
import JourneyCore

@MainActor
final class PhotoWatchRuntime {
    let sourceID: UUID
    let token = UUID()
    let access: PhotoSourceWatchAccess
    let stream: PhotoSourceEventStream
    let inbox: PhotoSourceEventInbox
    var input: Task<Void, Never>?
    var quiet = PhotoArrivalQuietGate()
    var progressAt: ContinuousClock.Instant?
    var inputBlocked = false
    init(sourceID: UUID, access: PhotoSourceWatchAccess, stream: PhotoSourceEventStream, inbox: PhotoSourceEventInbox) {
        self.sourceID = sourceID; self.access = access; self.stream = stream; self.inbox = inbox
    }
    func stop() { input?.cancel(); stream.stop(); inbox.finish() }
}
