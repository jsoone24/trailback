import SwiftUI
import JourneyCore

extension ArchiveStore {
    var photoContentIndex: PhotoContentIndex { snapshot?.photoContentIndex ?? .empty }

    func contentOnlySearchMatch(for photo: PhotoRecord) -> PhotoContentDocument? {
        guard !search.isEmpty, !photo.relativePath.localizedStandardContains(search),
              photo.metadata.camera?.localizedStandardContains(search) != true,
              let document = photoContentIndex.document(for: photo.id),
              document.matches(search) || semanticSearch.activeResult?.matches[photo.id]?.reviewID == document.reviewID else { return nil }
        return document
    }

    func openPhotoDescriptionHistory(_ document: PhotoContentDocument) {
        guard !isBusy, selectedPhotoID == document.photoID,
              photoContentIndex.document(for: document.photoID)?.reviewID == document.reviewID else { return }
        aiSelectedJobID = document.jobID
        navigation = "ai"
    }
}
