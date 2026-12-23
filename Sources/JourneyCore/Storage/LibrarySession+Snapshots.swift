import Foundation
#if canImport(os)
import os
#endif

/// Copies of Archive.sqlite the app makes on its own, inside the library: before an automatic
/// pass rewrites many records of a trip, and once a day otherwise. The newest two are kept, and the
/// newest copy at least a day old, so a run of bad automatic passes cannot push out the last copy made
/// before them. A copy is skipped when the disk is short of room.
/// A copy that cannot be made never stops the work it was made for; the failure is logged.
/// The automatic copies are made only by a session that keeps them (`LibrarySession.keepsAutomaticCopies`),
/// which the app does not, so the library is never copied automatically.
///
/// The copy made before the owner deletes a trip or removes a folder has a name of its own
/// ("Archive-before-removal-…") and is outside that rotation: each is kept for `removalKeptAge`,
/// and the newest one stays after that too.
enum ArchiveSnapshots {
    static let folderName = "Snapshots"
    static let kept = 2
    /// The newest copy at least this old stays besides the newest ones.
    static let anchorAge: TimeInterval = 24 * 60 * 60
    /// Room to leave free besides the copy itself, so a copy never fills the disk.
    static let spareBytes: Int64 = 5_000_000_000
    /// An automatic rewrite within this long of the newest copy is already covered by it.
    static let rewriteInterval: TimeInterval = 30 * 60
    static let dailyInterval: TimeInterval = 24 * 60 * 60
    static let removalPrefix = "Archive-before-removal-"
    /// How long each copy made before a removal is kept at least.
    static let removalKeptAge: TimeInterval = 14 * 24 * 60 * 60
    static let log = Logger(subsystem: AppIdentity.logSubsystem, category: "snapshots")

    static func folder(forDatabase database: URL) -> URL {
        database.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
    }

    private static func formatter() -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .gmt
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }

    static func name(at date: Date) -> String { "Archive-\(formatter().string(from: date)).sqlite" }
    static func removalName(at date: Date) -> String { "\(removalPrefix)\(formatter().string(from: date)).sqlite" }

    /// The automatic copies in the folder, oldest first, with the moment each name gives (UTC).
    /// Other files, the copies made before a removal among them, are ignored.
    static func copies(in folder: URL) -> [(url: URL, date: Date)] { copies(in: folder, prefix: "Archive-") }
    /// The copies made before a removal, oldest first.
    static func removalCopies(in folder: URL) -> [(url: URL, date: Date)] { copies(in: folder, prefix: removalPrefix) }

    private static func copies(in folder: URL, prefix: String) -> [(url: URL, date: Date)] {
        let parse = formatter()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> (URL, Date)? in
            guard name.hasPrefix(prefix), name.hasSuffix(".sqlite"), name.count == prefix.count + "yyyyMMdd-HHmmss.sqlite".count,
                  let date = parse.date(from: String(name.dropFirst(prefix.count).dropLast(".sqlite".count))) else { return nil }
            return (folder.appendingPathComponent(name), date)
        }.sorted { $0.1 < $1.1 }
    }

    /// The newest copy of either kind.
    static func newest(in folder: URL) -> URL? {
        (copies(in: folder) + removalCopies(in: folder)).max { $0.date < $1.date }?.url
    }

    /// The copies to remove: all but the newest `kept` and the newest one at least `anchorAge` old.
    static func surplus(_ all: [(url: URL, date: Date)], now: Date) -> [(url: URL, date: Date)] {
        let anchor = all.last { now.timeIntervalSince($0.date) >= anchorAge }?.url
        return all.dropLast(kept).filter { $0.url != anchor }
    }
    /// The copies made before a removal to remove: those older than `removalKeptAge`, except the newest.
    static func removalSurplus(_ all: [(url: URL, date: Date)], now: Date) -> [(url: URL, date: Date)] {
        all.dropLast().filter { now.timeIntervalSince($0.date) >= removalKeptAge }
    }
    static func freeBytes(at folder: URL) -> Int64? {
        let path = folder.standardizedFileURL.path
        if let room = roomForTests.withLock({ $0.first { path.hasPrefix($0.key) }?.value }) { return room }
        #if canImport(Darwin)
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        #else
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]))?.volumeAvailableCapacity.map(Int64.init)
        #endif
    }
    /// The room tests give the folders under a path, so that copies and compaction behave the same on
    /// any disk. Nothing sets it outside the tests.
    static let roomForTests = OSAllocatedUnfairLock<[String: Int64]>(initialState: [:])
    static func setRoomForTests(_ room: Int64?, under folder: URL) {
        let path = folder.standardizedFileURL.path
        roomForTests.withLock { $0[path] = room }
    }
    /// The size of the Archive.sqlite the copies folder sits beside.
    static func databaseBytes(next folder: URL) -> Int64? {
        let file = folder.deletingLastPathComponent().appendingPathComponent("Archive.sqlite")
        return (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value
    }

    /// Writes an automatic copy unless one newer than `interval` exists, or a copy before a removal,
    /// then removes the copies the rules above no longer keep.
    /// Returns the new copy, or nil when none was needed or it could not be made.
    static func take(_ database: Database, folder: URL, now: Date, unlessNewerThan interval: TimeInterval, reason: String,
                     beforeRemoval: Bool = false) -> URL? {
        if !beforeRemoval, let latest = copies(in: folder).last?.date, now.timeIntervalSince(latest) < interval, latest <= now { return nil }
        let target = folder.appendingPathComponent(beforeRemoval ? removalName(at: now) : name(at: now))
        let partial = folder.appendingPathComponent(".\(target.lastPathComponent).partial")
        do {
            guard !database.isInTransaction else { throw LibraryError.database(String(localized: "사본은 진행 중인 저장 밖에서만 만듭니다.")) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let room = freeBytes(at: folder), let size = databaseBytes(next: folder), room < size * 2 + spareBytes {
                throw LibraryError.database(String(localized: "디스크 여유 공간이 부족해 사본을 건너뜁니다."))
            }
            // A copy cut short by a crash is never one of the kept copies: only this exact name is removed.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            where name.hasSuffix(".sqlite.partial") && [".Archive-", ".\(removalPrefix)"].contains(where: { prefix in
                name.hasPrefix(prefix) && name.count == prefix.count + "yyyyMMdd-HHmmss.sqlite.partial".count }) {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
            try database.snapshot(to: partial)
            try FileManager.default.moveItem(at: partial, to: target)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            log.error("Automatic library copy (\(reason, privacy: .public)) failed: \(String(describing: error), privacy: .public)")
            return nil
        }
        for old in surplus(copies(in: folder), now: now) + removalSurplus(removalCopies(in: folder), now: now) {
            do { try FileManager.default.removeItem(at: old.url) }
            catch { log.error("Could not remove an old library copy: \(String(describing: error), privacy: .public)") }
        }
        return target
    }
}

extension LibrarySession {
    /// Where the automatic copies of this library's database are kept.
    public nonisolated var snapshotsURL: URL { url.appendingPathComponent(ArchiveSnapshots.folderName, isDirectory: true) }

    /// Before an automatic pass rewrites many records of a trip: a copy of the database as it was.
    @discardableResult func snapshotBeforeAutomaticRewrite(_ reason: String, now: Date = Date()) -> URL? {
        guard keepsAutomaticCopies else { return nil }
        return ArchiveSnapshots.take(database, folder: snapshotsURL, now: now, unlessNewerThan: ArchiveSnapshots.rewriteInterval, reason: reason)
    }

    /// At most one copy a day while the library is in use. Runs on the library, never on the main thread.
    @discardableResult public func takeDailySnapshotIfDue(now: Date = Date()) -> URL? {
        guard keepsAutomaticCopies else { return nil }
        return ArchiveSnapshots.take(database, folder: snapshotsURL, now: now, unlessNewerThan: ArchiveSnapshots.dailyInterval, reason: "daily")
    }
    /// Turns the automatic copies on or off for this session (`keepsAutomaticCopies`).
    public func setKeepsAutomaticCopies(_ keeps: Bool) { keepsAutomaticCopies = keeps }
}
