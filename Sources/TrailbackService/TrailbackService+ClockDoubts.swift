import Foundation
import JourneyCore

/// 카메라 시계 의심 (`ArchiveStore.refreshPhotoDoubts`, `dismissClockDoubt`): cameras whose photos' light does not fit the
/// time they say, one row each on the first day the camera has a photo, and a line for each of its photos. They come from the
/// light readings the idle reading keeps, so with 사진 장면 읽기 off there are none. Answering is a record, never an edit.
struct ClockDoubtsParams: Decodable { let tripID: UUID }
struct ClockDoubtAnswerParams: Decodable { let tripID: UUID; let camera: String; let dismissed: Bool }
struct ClockDoubtValue: Encodable, Sendable {
    let camera: String, dayID: String, photoID: UUID, words: String
    /// Every photo of that camera on the trip: each shows `words` in its inspector.
    let photoIDs: [UUID]
}
struct ClockDoubtsResult: Encodable, Sendable { let doubts: [ClockDoubtValue] }

extension TrailbackService {
    func clockDoubts(_ tripID: UUID) async throws -> ClockDoubtsResult {
        guard LocalAIFeature.sceneReading.isOn() else { return ClockDoubtsResult(doubts: []) }
        let session = try openSession()
        let trip = try await loadTrip(tripID, reloading: false)
        guard !trip.days.isEmpty else { return ClockDoubtsResult(doubts: []) }
        let flags = try await session.clockLightFlags(workspace: trip.workspace, days: trip.days)
        let photos = trip.workspace.photos
        return ClockDoubtsResult(doubts: flags.compactMap { flag in
            PhotoClockLight.place(of: flag, photos: photos, days: trip.days).map {
                ClockDoubtValue(camera: flag.camera, dayID: $0.day.id, photoID: $0.photoID, words: flag.line,
                                photoIDs: flag.photoIDs.sorted { $0.uuidString < $1.uuidString })
            }
        })
    }

    /// [×]: "the clock is right" for that camera, or (`dismissed` false) the suggestion brought back.
    func answerClockDoubt(_ input: ClockDoubtAnswerParams) async throws -> ClockDoubtsResult {
        let session = try openSession()
        if input.dismissed { try await session.dismissClockDoubt(camera: input.camera, tripID: input.tripID) }
        else { try await session.reopenClockDoubt(camera: input.camera, tripID: input.tripID) }
        return try await clockDoubts(input.tripID)
    }
}
