import Foundation

/// Pairing is a filename/camera/wall-time inference, distinct from byte identity.
public struct PhotoRelationships: Sendable {
    private var companions: [UUID: [UUID]] = [:]
    private var representatives: [UUID: UUID] = [:]
    private var digestForID: [UUID: String] = [:]
    private var digestGroups: [String: [UUID]] = [:]
    private static let renderedExtensions: Set<String> = ["jpg", "jpeg", "heic", "heif", "hif", "tif", "tiff"]

    public init(photos: [PhotoRecord]) {
        for photo in photos {
            if let digest = photo.contentDigest {
                digestForID[photo.id] = digest
                digestGroups[digest, default: []].append(photo.id)
            }
        }
        let groups = Dictionary(grouping: photos) { photo in
            photo.sourceID.uuidString + "/" + (photo.relativePath as NSString).deletingPathExtension
        }
        // A photo's path names a file, so its URL is made against a fixed root without asking the file
        // system whether it is a folder or where the working directory is (two lookups per photo);
        // the last component, and so the extension, is the same.
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        func pathExtension(_ photo: PhotoRecord) -> String {
            URL(fileURLWithPath: photo.relativePath, isDirectory: false, relativeTo: root).pathExtension.lowercased()
        }
        for members in groups.values {
            let extensions = members.map(pathExtension)
            let raw = zip(members, extensions).filter { PhotoDecoder.rawExtensions.contains($0.1) }.map(\.0)
            let rendered = zip(members, extensions).filter { Self.renderedExtensions.contains($0.1) }.map(\.0)
            for photo in raw {
                let matching = rendered.filter {
                    photo.metadata.capturedAt != nil && photo.metadata.camera != nil &&
                    photo.metadata.capturedAt == $0.metadata.capturedAt && photo.metadata.camera == $0.metadata.camera
                }.sorted { $0.relativePath < $1.relativePath }
                guard let preferred = matching.first else { continue }
                let ids = [photo.id] + matching.map(\.id)
                for id in ids {
                    companions[id] = Array(Set((companions[id] ?? []) + ids.filter { $0 != id })).sorted { $0.uuidString < $1.uuidString }
                    representatives[id] = preferred.id
                }
            }
        }
    }
    public func companionIDs(for id: UUID) -> [UUID] { companions[id] ?? [] }
    public func representativeID(for id: UUID) -> UUID { representatives[id] ?? id }
    public func duplicateIDs(for id: UUID) -> [UUID] {
        guard let digest = digestForID[id] else { return [] }
        return (digestGroups[digest] ?? []).filter { $0 != id }
    }
    public func duplicateCount(for id: UUID) -> Int {
        guard let digest = digestForID[id] else { return 0 }
        return max(0, (digestGroups[digest]?.count ?? 0) - 1)
    }
}
