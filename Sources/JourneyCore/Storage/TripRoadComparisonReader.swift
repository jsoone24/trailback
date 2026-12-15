import Foundation

/// Only the read-only comparison operations are exposed. The foreground library
/// actor can open photos and save edits while this reader is matching roads.
public struct TripRoadComparisonReader: Sendable {
    private let session: LibrarySession
    init(session: LibrarySession) { self.session = session }

    public func prepare(tripID: UUID) async throws -> TripRoadFileContext {
        try await session.prepareTripRoadFileComparison(tripID: tripID)
    }

    public func compare(_ input: TripRoadMapInput, context: TripRoadFileContext, analysisID: UUID, mode: RoadMode,
                        progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> RecallRoadSourcePreview {
        try await session.compareTripRoadMap(input, context: context, analysisID: analysisID, mode: mode, progress: progress)
    }

    public func verify(_ context: TripRoadFileContext) async throws {
        try await session.verifyRoadFileContext(context)
    }
}
