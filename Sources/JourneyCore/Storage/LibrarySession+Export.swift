import Foundation

extension LibrarySession {
    /// Sidecars are new files in an explicitly selected output folder. Never overwrite.
    public func exportSidecar(photoID: UUID, to folder: URL) throws -> URL {
        guard let photo = try database.photo(id: photoID) else { throw LibraryError.temporal(String(localized: "보관함에서 사진을 찾을 수 없습니다.")) }
        let snapshot = try temporalSnapshot()
        // A file that leaves the library says only what every record behind it supports.
        guard !database.leftOutRows(of: "photos", "clockRevision", "locationRevision", "evidenceSource", "trackPoints") else {
            throw LibraryError.temporal(String(localized: "보관함에 읽지 못한 기록이 있어 이 사진의 촬영 시각과 위치를 확인할 수 없습니다. 자동 사본이나 백업에서 보관함을 되살린 뒤 내보내세요."))
        }
        guard !snapshot.locationIsStale(for: photoID) else { throw LibraryError.temporal(String(localized: "이 위치는 촬영 시각을 바꾸기 전에 검토한 값입니다. 새 위치 제안을 검토하거나 사진에 기록된 GPS로 복원한 뒤 내보내세요.")) }
        try verifyAIPhotoPlaceReferences(snapshot.locationRevision(for:photoID)?.manualAnchor?.aiExplanation.map { [$0] } ?? [])
        try verifyPhotoMapPlaceReferences(snapshot.locationRevision(for:photoID)?.manualAnchor?.mapPlace.map { [$0] } ?? [])
        let time = try CameraClock.resolve(photo.metadata, parameters: snapshot.clockParameters(for: photoID))
        if let revision = snapshot.locationRevision(for:photoID), let estimate = revision.estimate {
            guard let currentTime = time.corrected, let source = snapshot.sources.first(where:{ $0.id == estimate.sourceID }) else {
                throw LibraryError.temporal(String(localized: "위치 제안의 현재 촬영 시각·원시 출처를 확인할 수 없습니다."))
            }
            let byID = Dictionary(uniqueKeysWithValues:snapshot.points.map { ($0.id,$0) })
            let proof = PhotoGeotagRouteEvidence.Proof(sourceID:source.id,sourceDigest:source.contentDigest,sourceKind:source.kind,
                points:estimate.evidencePointIDs.compactMap { byID[$0] })
            if estimate.kind == .interpolated && estimate.parameters == nil {
                _ = try PhotoGeotagRouteEvidence.validateSupport(proof,revision:revision,time:currentTime,clockRevisionID:snapshot.clockRevision(for:photoID)?.id)
            } else {
                try PhotoGeotagRouteEvidence.validate(proof,revision:revision,time:currentTime,clockRevisionID:snapshot.clockRevision(for:photoID)?.id)
            }
            try verifyPhotoGeotagRouteProofs([proof],temporal:snapshot)
        }
        let data = try XMPWriter.sidecar(photo: photo, time: time, clockRevision: snapshot.clockRevision(for: photoID), location: snapshot.locationRevision(for: photoID))
        let access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let file = try SafePath.resolve("\(photo.filename).\(photo.id.uuidString).journey.xmp", under: folder)
        try ExclusiveFileExport.write(data, to: file)
        return file
    }
    public func exportRawEvidence(sourceID: UUID, to folder: URL) throws -> URL {
        guard let source = try database.entities("evidenceSource", as: EvidenceSource.self).first(where: { $0.id == sourceID }),
              let data = try rawEvidence(sourceID: sourceID) else { throw LibraryError.temporal(String(localized: "보관함에서 해당 위치 자료를 찾을 수 없습니다.")) }
        let access = ScopedAccess(folder)
        defer { withExtendedLifetime(access) {} }
        try validateExternalExportDestination(folder)
        let suffix = source.kind == .gpx ? "gpx" : "json"
        let file = try SafePath.resolve("Evidence-\(source.id.uuidString).\(suffix)", under: folder)
        try ExclusiveFileExport.write(data, to: file)
        return file
    }

    /// Checks placement of a selected local file or folder; it does not write, reserve a path,
    /// authorize replacement, or validate the output format or available space. Call while
    /// holding the selected URL's scoped access. Managed backup omits arbitrary exports.
    public nonisolated func validateExternalExportDestination(_ destination: URL) throws {
        guard destination.isFileURL else { throw LibraryError.exportDestination(String(localized: "내보낼 로컬 파일 또는 폴더를 선택하세요.")) }
        let target = try canonicalExportLocation(destination)
        let catalog = try canonicalExportLocation(url)
        let insideCurrent = target.path == catalog.path || target.path.hasPrefix(catalog.path + "/")
        let insidePackage = target.pathComponents.contains { AppIdentity.isLibraryName($0) }
        guard !insideCurrent, !insidePackage else {
            throw LibraryError.exportDestination(String(localized: "보관함 패키지 안에는 내보낼 수 없습니다. 패키지 밖의 일반 폴더를 선택하고, 내보낸 파일은 별도로 보관하세요."))
        }
    }

    /// A not-yet-created leaf can prevent Foundation from resolving its parent aliases.
    /// Resolve an existing ancestor before normalizing parent components, then append the
    /// missing suffix. A dangling final or
    /// intermediate link must follow its target rather than look like an ordinary new name.
    private nonisolated func canonicalExportLocation(_ location: URL) throws -> URL {
        let manager = FileManager.default
        var candidate = location
        resolveLinks: for _ in 0..<40 {
            var ancestor = candidate
            var missing: [String] = []
            while !manager.fileExists(atPath: ancestor.path) {
                if let link = try? manager.destinationOfSymbolicLink(atPath: ancestor.path) {
                    let target = link.hasPrefix("/") ? URL(fileURLWithPath: link)
                        : ancestor.deletingLastPathComponent().appendingPathComponent(link)
                    candidate = missing.reversed().reduce(target) { $0.appendingPathComponent($1) }
                    continue resolveLinks
                }
                let parent = ancestor.deletingLastPathComponent()
                guard parent.path != ancestor.path else { break }
                missing.append(ancestor.lastPathComponent)
                ancestor = parent
            }
            return missing.reversed().reduce(ancestor.resolvingSymlinksInPath()) {
                $0.appendingPathComponent($1)
            }.standardizedFileURL
        }
        throw LibraryError.exportDestination(String(localized: "내보낼 위치를 확인할 수 없습니다. 연결된 일반 폴더를 다시 선택하세요."))
    }
}
