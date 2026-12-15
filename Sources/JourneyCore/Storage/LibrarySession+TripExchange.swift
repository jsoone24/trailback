import CoreGraphics
import CSQLite
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a received trip file holds, read before anything is taken in.
public struct TripPackageSummary: Sendable, Equatable {
    public let tripID: UUID
    public let title: String
    public let photoCount: Int
    public let exportedAt: Date
}

/// What `exportTrip` wrote.
public struct TripExport: Sendable, Equatable {
    public let records: Int
    public let photos: Int
    /// Photos whose original could not be read: the file carries their stored preview instead.
    public let photosWithoutOriginal: Int
    public let bytes: Int64
}

/// One trip, with the routes, places and photo readings already worked out, in one file another
/// library takes in as it is: nothing is calculated again on the receiving side. Every record goes
/// across unchanged (the same ids, bytes and order), because the trip screen shows a route only while
/// what it was worked out from is exactly what the library holds. The photos travel as the stored
/// previews and as viewing copies (`viewingLongSide`); the originals stay with the sender.
extension LibrarySession {
    /// The extension a new trip file gets, and the long side of the viewing copy made of each photo.
    public static let tripPackageExtension = "trailbacktrip"
    /// Every extension a trip file may have: files sent before the rename keep theirs and still come in.
    /// The file inside is the same either way.
    public static let tripPackageExtensions = [tripPackageExtension, "journeytrip"]
    public static let viewingLongSide = 2048
    static let tripPackageFormat = "1"
    /// The library folder the viewing copies of received photos are kept in.
    public nonisolated var receivedPhotosDirectory: URL { url.appendingPathComponent("ReceivedPhotos", isDirectory: true) }
    nonisolated func receivedPhotoURL(_ id: UUID) -> URL { receivedPhotosDirectory.appendingPathComponent("\(id.uuidString).jpg") }

    /// The viewing copy of a received photo, when the library holds one.
    public nonisolated func receivedPhotoData(for id: UUID) -> Data? {
        try? Data(contentsOf: receivedPhotoURL(id), options: .mappedIfSafe)
    }

    /// Kinds that belong to the library or to work outside a recalled trip (planning, live recording,
    /// the local model's budget), never to a trip someone else looks at.
    static let tripExchangeLeftOutKinds: Set<String> = [
        "aiPolicy", "aiBudget", "aiConsent", "aiReservation", "aiClaim", "aiSettlement", "photoArrivalQueue",
        "travelSession", "travelSessionEvent", "travelRouteBasis", "travelRouteChoice",
        "plannedRouteProposal", "plannedRouteReview", "photoSimilarityScope", "photoSimilarityJob", "photoSimilarityResult",
        "knowledgeCapture", "knowledgeRevision", "knowledgeEvidenceLink",
        "aiJournalJob", "aiJournalResult", "aiJournalReview", "aiJournalBlob",
        "aiRouteLanguageJob", "aiRouteLanguageResult", "aiRouteLanguageReview", "aiRouteLanguageBlob",
        "aiSemanticTextJob", "aiSemanticTextResult", "aiSemanticTextReview", "aiSemanticTextBlob",
    ]
    /// The path every placeholder folder of received photos starts with.
    static let receivedFolderPrefix = "/Journey 받은 여행/"

    /// Writes the trip to `destination` (a new file). `progress` gets (done, total) while the photos'
    /// viewing copies are made, off this actor.
    public func exportTrip(_ tripID: UUID, to destination: URL,
                           progress: @escaping @Sendable (Int, Int) -> Void = { _, _ in }) async throws -> TripExport {
        // The road areas kept in the road cache go too.
        database.prepareRoadCache()
        let plan = try tripExchangePlan(tripID)
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".\(destination.lastPathComponent).partial")
        try? FileManager.default.removeItem(at: partial)
        do {
            try copyTripRecords(plan, to: partial)
            let package = try TripPackageFile(url: partial)
            try package.setMeta([
                "format": Self.tripPackageFormat, "tripID": tripID.uuidString, "title": plan.title,
                "photoCount": String(plan.photos.count), "exportedAt": String(Date().timeIntervalSince1970),
            ])
            // Stored previews and pasted memo files go as they are.
            for photo in plan.photos {
                if let data = thumbnailData(for: photo.id) { try package.put("thumb/\(photo.id.uuidString)", data) }
                if let data = receivedPhotoData(for: photo.id) { try package.put("view/\(photo.id.uuidString)", data) }
            }
            for name in plan.attachments {
                if let data = try? Data(contentsOf: journalAttachmentsDirectory.appendingPathComponent(name)) { try package.put("attachment/\(name)", data) }
            }
            // Viewing copies from the originals, side by side and off this actor; a photo already received
            // keeps the copy it came with, and one whose original cannot be read goes with its preview only.
            let wanted = plan.photos.filter { receivedPhotoData(for: $0.id) == nil }
            let leases = try resolveAll(plan.sources)
            let roots = Dictionary(uniqueKeysWithValues: zip(plan.sources.map(\.id), leases).compactMap { id, lease in lease.map { (id, $0) } })
            var missing = 0, done = plan.photos.count - wanted.count
            progress(done, plan.photos.count)
            try await withThrowingTaskGroup(of: (UUID, Data?).self) { group in
                var queue = wanted.makeIterator()
                func next() -> Bool {
                    guard let photo = queue.next() else { return false }
                    let root = roots[photo.sourceID]
                    group.addTask {
                        try Task.checkCancellation()
                        guard let root, let file = try? SafePath.resolve(photo.relativePath, under: root.url),
                              (try? FileFingerprint.read(file)) == photo.fingerprint else { return (photo.id, nil) }
                        return (photo.id, withExtendedLifetime(root) { Self.viewingCopy(of: file) })
                    }
                    return true
                }
                for _ in 0..<max(2, ProcessInfo.processInfo.activeProcessorCount - 2) where next() {}
                while let (id, data) = try await group.next() {
                    if let data { try package.put("view/\(id.uuidString)", data) } else { missing += 1 }
                    done += 1
                    progress(done, plan.photos.count)
                    _ = next()
                }
            }
            withExtendedLifetime(leases) {}
            try package.close()
            // The save panel already asked before an existing file is replaced.
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: destination)
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0
            return TripExport(records: plan.entityIDs.count, photos: plan.photos.count, photosWithoutOriginal: missing, bytes: size)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
    }

    /// Reads what a trip file holds without taking anything in.
    public nonisolated static func tripPackageSummary(at file: URL) throws -> TripPackageSummary {
        let package = try TripPackageFile(url: file, readOnly: true)
        defer { try? package.close() }
        let meta = try package.meta()
        guard meta["format"] == tripPackageFormat, let id = meta["tripID"].flatMap(UUID.init(uuidString:)) else {
            throw LibraryError.invalidLibrary(String(localized: "Trailback 여행 파일이 아니거나 이 버전에서 읽을 수 없는 형식입니다."))
        }
        return TripPackageSummary(tripID: id, title: meta["title"] ?? "", photoCount: Int(meta["photoCount"] ?? "") ?? 0,
            exportedAt: Date(timeIntervalSince1970: Double(meta["exportedAt"] ?? "") ?? 0))
    }

    /// Takes a trip file in: its records exactly as they were, its photos as received photos whose
    /// originals are elsewhere (their stored previews and viewing copies show instead), and its memo files.
    /// A trip the library already holds is refused, as is a file whose records clash with this library's.
    @discardableResult public func importTrip(from file: URL) throws -> TripPackageSummary {
        let summary = try Self.tripPackageSummary(at: file)
        let trip = summary.tripID.uuidString
        let existing = try database.scalar("""
            SELECT count(*) FROM entities\(database.indexedBy("entities_trip_revision_trip")) WHERE kind='tripRevision' AND \(Database.tripOfRevision)=?
            """, [.text(trip)])
        guard existing == "0" else { throw LibraryError.invalidLibrary(String(localized: "이 여행은 이미 보관함에 있거나 이 보관함에서 삭제한 여행입니다.")) }
        // Files first, so that records never stand without their previews; those written here go if the records fail.
        var written: [URL] = []
        do {
            let package = try TripPackageFile(url: file, readOnly: true)
            defer { try? package.close() }
            let files = FileManager.default
            try files.createDirectory(at: receivedPhotosDirectory, withIntermediateDirectories: true)
            try files.createDirectory(at: journalAttachmentsDirectory, withIntermediateDirectories: true)
            try package.forEachFile { name, data in
                let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { return }
                let target: URL
                switch parts[0] {
                case "thumb": guard let id = UUID(uuidString: parts[1]) else { return }; target = thumbnailURL(id)
                case "view": guard let id = UUID(uuidString: parts[1]) else { return }; target = receivedPhotoURL(id)
                case "attachment":
                    guard !parts[1].contains("/"), !parts[1].hasPrefix(".") else { return }
                    target = journalAttachmentsDirectory.appendingPathComponent(parts[1])
                default: return
                }
                guard !files.fileExists(atPath: target.path) else { return }
                try data.write(to: target, options: .atomic)
                written.append(target)
            }
            try takeTripRecords(from: file, tripID: trip)
        } catch {
            for url in written { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        previewWorkspaceCache = nil; tripRoutingCache = nil; forgetRoutingReads(); overviewRoadInventory = nil
        return summary
    }

    /// The file's records into this library in one transaction. Received photo folders and photos a
    /// trip received before already holds are kept once; anything else that clashes refuses the whole file.
    private func takeTripRecords(from file: URL, tripID trip: String) throws {
        database.prepareRoadCache()
        try database.execute("ATTACH DATABASE ? AS pkg", [.text(file.path)])
        defer { try? database.execute("DETACH DATABASE pkg") }
        try database.execute("BEGIN IMMEDIATE")
        do {
            let prefix = Self.receivedFolderPrefix + "%"
            guard try database.scalar("""
                SELECT count(*) FROM pkg.sources p JOIN main.sources m ON m.id=p.id OR m.path=p.path
                WHERE NOT (m.id=p.id AND m.path=p.path AND m.path LIKE ?)
                """, [.text(prefix)]) == "0",
                  try database.scalar("""
                SELECT count(*) FROM pkg.photos p JOIN main.photos m ON m.id=p.id
                WHERE m.source_id NOT IN (SELECT id FROM main.sources WHERE path LIKE ?)
                """, [.text(prefix)]) == "0" else {
                throw LibraryError.invalidLibrary(String(localized: "이 보관함에 이미 있는 사진이 들어 있어 가져올 수 없습니다."))
            }
            try database.execute("INSERT OR IGNORE INTO main.sources(id,path,payload) SELECT id,path,payload FROM pkg.sources WHERE path LIKE ?", [.text(prefix)])
            try database.execute("INSERT OR IGNORE INTO main.photos(id,source_id,path,payload) SELECT id,source_id,path,payload FROM pkg.photos")
            // Only this trip's records and the records they lean on: never the library's own kinds, nor another
            // trip's revision. Records shared with what the library already holds (a map area both have) are kept once.
            let leftOut = String(decoding: try JSONEncoder().encode(Array(Self.tripExchangeLeftOutKinds)), as: UTF8.self)
            try database.execute("""
                INSERT INTO main.entities(id,kind,payload) SELECT id,kind,payload FROM pkg.entities
                WHERE id NOT IN (SELECT id FROM main.entities) AND kind NOT IN (SELECT value FROM json_each(?))
                  AND NOT (kind='tripRevision' AND \(Database.tripOfRevision) IS NOT ?)
                ORDER BY rowid
                """, [.text(leftOut), .text(trip)])
            try database.execute("INSERT OR IGNORE INTO main.evidence_raw(source_id,sha256,bytes) SELECT source_id,sha256,bytes FROM pkg.evidence_raw")
            // Bytes this library already holds under another record cannot be kept twice, and without them the
            // trip's routes could not be shown: the file is refused rather than taken in without them.
            guard try database.scalar("SELECT count(*) FROM pkg.evidence_raw WHERE source_id NOT IN (SELECT source_id FROM main.evidence_raw)") == "0" else {
                throw LibraryError.invalidLibrary(String(localized: "이 보관함에 같은 위치 기록이나 지도 파일이 다른 이름으로 있어 이 여행을 받을 수 없습니다."))
            }
            try database.execute("INSERT OR IGNORE INTO main.track_points(id,source_id,time,payload) SELECT id,source_id,time,payload FROM pkg.track_points")
            if try database.scalar("SELECT count(*) FROM pkg.network_bytes") != "0" {
                guard database.hasRoadCache else { throw LibraryError.invalidLibrary(String(localized: "이 보관함의 지도 저장소를 열 수 없어 여행의 지도 자료를 넣지 못했습니다.")) }
                // An area this road cache already keeps packed is there already.
                let packed = database.hasPackedRoads ? " AND source_id NOT IN (SELECT source_id FROM cache.network_packed)" : ""
                try database.execute("INSERT OR IGNORE INTO cache.network_bytes(source_id,sha256,bytes) SELECT source_id,sha256,bytes FROM pkg.network_bytes WHERE 1\(packed)")
                guard try database.scalar("SELECT count(*) FROM pkg.network_bytes WHERE source_id NOT IN (SELECT source_id FROM cache.network_bytes)\(packed)") == "0" else {
                    throw LibraryError.invalidLibrary(String(localized: "이 보관함에 같은 지도 자료가 다른 이름으로 있어 이 여행을 받을 수 없습니다."))
                }
                try database.markCurrentFormat()
            }
            try database.execute("COMMIT")
        } catch { try? database.execute("ROLLBACK"); throw error }
    }

    // MARK: - What goes

    struct TripExchangePlan {
        let title: String
        let entityIDs: [String]
        let photos: [PhotoRecord]
        let sources: [SourceRecord]
        let attachments: [String]
    }

    /// The trip's records: every one that names the trip, its revisions, its photos, its folders or its
    /// location records, and then every record those name, until nothing new is named. A record of
    /// another trip (or of another trip's revision) never goes, nor do the library's own kinds
    /// (`tripExchangeLeftOutKinds`); other photos named in passing are not followed.
    func tripExchangePlan(_ tripID: UUID) throws -> TripExchangePlan {
        guard let revision = try tripSnapshot().trips.first(where: { $0.trip.id == tripID }) else {
            throw LibraryError.invalidLibrary(String(localized: "보관함에서 여행을 찾을 수 없습니다."))
        }
        let trip = revision.trip
        var revisionIDs = Set<String>()
        try database.forEachRow("SELECT id, x'' FROM entities\(database.indexedBy("entities_trip_revision_trip")) WHERE kind='tripRevision' AND \(Database.tripOfRevision)=?",
            [.text(tripID.uuidString)]) { id, _ in revisionIDs.insert(id) }
        let photoIDs = Set(trip.photoIDs)
        let photos = try database.photos().filter { photoIDs.contains($0.id) }
        let allPhotoIDs = Set(try database.photos().map { $0.id.uuidString })
        let sourceIDs = Set(photos.map(\.sourceID))
        let sources = try database.sources().filter { sourceIDs.contains($0.id) }
        var journals = Set<String>()
        try database.forEachRow("SELECT id, x'' FROM entities WHERE kind='journalDay' AND json_valid(CAST(payload AS TEXT)) AND json_extract(CAST(payload AS TEXT),'$.tripID')=?",
            [.text(tripID.uuidString)]) { id, _ in journals.insert(id) }
        let scope = TripExchangeScope(tripID: tripID.uuidString, revisions: revisionIDs, photos: Set(photoIDs.map(\.uuidString)), journals: journals)
        var kinds: [String: String] = [:]
        try database.forEachRow("SELECT id, CAST(kind AS BLOB) FROM entities") { id, kind in kinds[id] = String(decoding: kind, as: UTF8.self) }

        var named = Set([tripID.uuidString] + revisionIDs + photoIDs.map(\.uuidString) + sourceIDs.map(\.uuidString) + trip.evidenceSourceIDs.map(\.uuidString))
        var frontier = named
        var included: [String] = [], includedSet = Set<String>()
        var attachments = Set<String>()
        while !frontier.isEmpty {
            var found: [(String, Data)] = []
            try database.forEachRow("SELECT id, payload FROM entities") { id, payload in
                guard !includedSet.contains(id), let kind = kinds[id], !Self.tripExchangeLeftOutKinds.contains(kind) else { return }
                var hit = frontier.contains(id)
                if !hit { Self.forEachQuotedUUID(in: payload) { if !hit, frontier.contains($0) { hit = true } } }
                guard hit, !scope.excludes(payload) else { return }
                found.append((id, payload))
            }
            var next = Set<String>()
            for (id, payload) in found {
                includedSet.insert(id); included.append(id)
                Self.forEachQuotedUUID(in: payload) { uuid in
                    if kinds[uuid] != nil, !allPhotoIDs.contains(uuid), !named.contains(uuid) { next.insert(uuid) }
                }
                if !named.contains(id) { next.insert(id) }
                Self.attachmentNames(in: payload, into: &attachments)
            }
            named.formUnion(next)
            frontier = next
        }
        return TripExchangePlan(title: trip.title, entityIDs: included, photos: photos, sources: sources, attachments: attachments.sorted())
    }

    /// The memo files a record points to (`journey-attachment:<name>`).
    static func attachmentNames(in payload: Data, into names: inout Set<String>) {
        let text = String(decoding: payload, as: UTF8.self)
        guard text.contains("journey-attachment:") else { return }
        let pattern = #/journey-attachment:([0-9A-Fa-f-]{36}\.[A-Za-z0-9]{1,8})/#
        for match in text.matches(of: pattern) { names.insert(String(match.output.1)) }
    }

    /// Copies the plan's rows into a new trip file, in the library's order, with the photo folders made
    /// placeholders: no path, bookmark or drive of the sender's goes along.
    func copyTripRecords(_ plan: TripExchangePlan, to file: URL) throws {
        try TripPackageFile(url: file).close()
        try database.execute("ATTACH DATABASE ? AS pkg", [.text(file.path)])
        defer { try? database.execute("DETACH DATABASE pkg") }
        // One read of the library for every table, as it stands at this moment.
        try database.execute("BEGIN IMMEDIATE")
        do { try copyTripRows(plan); try database.execute("COMMIT") } catch { try? database.execute("ROLLBACK"); throw error }
    }

    private func copyTripRows(_ plan: TripExchangePlan) throws {
        let ids = String(decoding: try JSONEncoder().encode(plan.entityIDs), as: UTF8.self)
        try database.execute("INSERT INTO pkg.entities(id,kind,payload) SELECT id,kind,payload FROM main.entities WHERE id IN (SELECT value FROM json_each(?)) ORDER BY rowid", [.text(ids)])
        try database.execute("INSERT INTO pkg.evidence_raw(source_id,sha256,bytes) SELECT source_id,sha256,bytes FROM main.evidence_raw WHERE source_id IN (SELECT value FROM json_each(?))", [.text(ids)])
        try database.execute("INSERT INTO pkg.track_points(id,source_id,time,payload) SELECT id,source_id,time,payload FROM main.track_points WHERE source_id IN (SELECT value FROM json_each(?)) ORDER BY rowid", [.text(ids)])
        if database.hasRoadCache {
            try database.execute("INSERT INTO pkg.network_bytes(source_id,sha256,bytes) SELECT source_id,sha256,bytes FROM cache.network_bytes WHERE source_id IN (SELECT value FROM json_each(?))", [.text(ids)])
            // Areas kept packed go into the file raw, one at a time, so the file reads as it always has.
            if database.hasPackedRoads {
                var packed: [(id: String, sha256: String)] = []
                try database.forEachTextRow("""
                    SELECT source_id, sha256 FROM cache.network_packed WHERE source_id IN (SELECT value FROM json_each(?))
                      AND source_id NOT IN (SELECT source_id FROM cache.network_bytes) ORDER BY source_id
                    """, [.text(ids)]) { row in
                    if let id = row[0], let digest = row[1] { packed.append((id, digest)) }
                }
                for area in packed {
                    // One that does not unpack to the bytes it was kept under is left out, as an area the
                    // road cache lost would be; the receiving library fetches it again.
                    guard let bytes = try database.cachedNetworkBytes(sourceID: area.id), FileDigest.sha256(bytes) == area.sha256 else { continue }
                    try database.execute("INSERT INTO pkg.network_bytes(source_id,sha256,bytes) VALUES(?,?,?)", [.text(area.id), .text(area.sha256), .data(bytes)])
                }
            }
        }
        let encoder = JSONEncoder()
        for source in plan.sources {
            let placeholder = SourceRecord(id: source.id, name: String(localized: "받은 여행 사진"), originalPath: Self.receivedFolderPrefix + source.id.uuidString,
                bookmark: Data(), libraryRelativePath: nil, volumeID: nil)
            try database.execute("INSERT INTO pkg.sources(id,path,payload) VALUES(?,?,?)",
                [.text(source.id.uuidString), .text(placeholder.originalPath), .data(try encoder.encode(placeholder))])
        }
        let photoIDs = String(decoding: try JSONEncoder().encode(plan.photos.map(\.id.uuidString)), as: UTF8.self)
        try database.execute("INSERT INTO pkg.photos(id,source_id,path,payload) SELECT id,source_id,path,payload FROM main.photos WHERE id IN (SELECT value FROM json_each(?))", [.text(photoIDs)])
    }

    /// A JPEG of the photo at `viewingLongSide`, turned upright as the stored previews are.
    nonisolated static func viewingCopy(of file: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: viewingLongSide,
                kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

/// Which records belong to the trip being sent, by what they say of themselves: a record of another
/// trip, of another trip's revision, of a photo outside the trip or of another trip's journal day stays.
struct TripExchangeScope {
    let tripID: String
    let revisions: Set<String>
    let photos: Set<String>
    let journals: Set<String>

    func excludes(_ payload: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return false }
        func differs(_ key: String, from allowed: (String) -> Bool) -> Bool {
            guard let value = object[key] as? String else { return false }
            return !allowed(value.uppercased())
        }
        if differs("tripID", from: { $0 == tripID }) { return true }
        if let trip = object["trip"] as? [String: Any], let other = trip["id"] as? String, other.uppercased() != tripID { return true }
        if differs("tripRevisionID", from: revisions.contains) { return true }
        if differs("photoID", from: photos.contains) { return true }
        if differs("journalID", from: journals.contains) { return true }
        return false
    }
}

/// The trip file itself: an SQLite database with the trip's rows in the library's own table layout,
/// its files by name, and a few facts about it.
final class TripPackageFile: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL, readOnly: Bool = false) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            sqlite3_close(handle); handle = nil
            throw LibraryError.invalidLibrary(String(localized: "여행 파일을 열 수 없습니다."))
        }
        if !readOnly {
            try run("""
                PRAGMA journal_mode=OFF;
                CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS entities(id TEXT PRIMARY KEY, kind TEXT NOT NULL, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS sources(id TEXT PRIMARY KEY, path TEXT NOT NULL, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS photos(id TEXT PRIMARY KEY, source_id TEXT NOT NULL, path TEXT NOT NULL, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS evidence_raw(source_id TEXT PRIMARY KEY, sha256 TEXT NOT NULL, bytes BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS track_points(id TEXT PRIMARY KEY, source_id TEXT NOT NULL, time REAL NOT NULL, payload BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS network_bytes(source_id TEXT PRIMARY KEY, sha256 TEXT NOT NULL, bytes BLOB NOT NULL);
                CREATE TABLE IF NOT EXISTS files(name TEXT PRIMARY KEY, bytes BLOB NOT NULL);
                """)
        } else {
            guard (try? meta()) != nil else {
                sqlite3_close(handle); handle = nil
                throw LibraryError.invalidLibrary(String(localized: "Trailback 여행 파일이 아닙니다."))
            }
        }
    }

    deinit { if let handle { sqlite3_close(handle) } }

    func close() throws {
        guard let handle else { return }
        guard sqlite3_close(handle) == SQLITE_OK else { throw LibraryError.database(String(localized: "여행 파일을 닫지 못했습니다.")) }
        self.handle = nil
    }

    private func run(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    private func failure() -> Error {
        LibraryError.database(handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? String(localized: "여행 파일"))
    }

    func setMeta(_ values: [String: String]) throws {
        for (key, value) in values {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)", -1, &statement, nil) == SQLITE_OK else { throw failure() }
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_text(statement, 1, key, -1, transient); sqlite3_bind_text(statement, 2, value, -1, transient)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        }
    }

    func meta() throws -> [String: String] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT key, value FROM meta", -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        var values: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            values[String(cString: sqlite3_column_text(statement, 0))] = String(cString: sqlite3_column_text(statement, 1))
        }
        return values
    }

    func put(_ name: String, _ data: Data) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "INSERT OR REPLACE INTO files(name,bytes) VALUES(?,?)", -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, name, -1, transient)
        _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
    }

    func forEachFile(_ body: (String, Data) throws -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, "SELECT name, bytes FROM files ORDER BY name", -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let name = String(cString: sqlite3_column_text(statement, 0))
            let count = Int(sqlite3_column_bytes(statement, 1))
            let data = count > 0 ? Data(bytes: sqlite3_column_blob(statement, 1), count: count) : Data()
            try body(name, data)
        }
    }
}
