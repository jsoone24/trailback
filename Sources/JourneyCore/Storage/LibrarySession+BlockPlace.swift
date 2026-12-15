import Foundation

extension LibrarySession {
    /// A photo given the place of the block it was put in (`BlockPlace`): an owner placement saved by
    /// `setPhotoPlaces` like any other, which adds no GPS observation and never touches the photo or its
    /// recorded GPS, and is undone by setting back the place it had.
    public enum BlockPlacement {
        public static let reason = "묶음에 넣은 사진 · 묶음 위치로 맞춤 · 원본 GPS는 그대로"
    }
}

extension TemporalSnapshot {
    /// The photos a block placement was ever written for, kept or put back: the rule that settles blocks
    /// made earlier (`BlockPlace.loosePhotos`) never places such a photo a second time.
    public var blockPlacedPhotoIDs: Set<UUID> {
        Set(locationRevisions.lazy.filter { $0.manualAnchor?.reason == LibrarySession.BlockPlacement.reason }.map(\.photoID))
    }
}
