import Foundation
import CSQLite
#if canImport(os)
import os
#endif

/// Actor-confined connection. A single statement or transaction owns every mutation.
final class Database {
    private(set) var migrationBackupURL: URL?
    /// The road cache file beside Archive.sqlite, and whether it is attached as `cache`.
    private(set) var roadCacheURL: URL?
    private(set) var hasRoadCache = false
    static let roadCacheName = "RoadCache.sqlite"
    static let roadCacheApplicationID = 0x4A524E43
    /// Rows the last full read of each kind could not decode and left out, by kind.
    private(set) var unreadableRows: [String: Int] = [:]
    private var loggedUnreadable: [String: Int] = [:]
    var unreadableRowCount: Int { unreadableRows.values.reduce(0, +) }
    /// Whether the last read of any of these kinds left a row out.
    func leftOutRows(of kinds: String...) -> Bool { kinds.contains { unreadableRows[$0] != nil } }
    private var handle: OpaquePointer?
    /// Where the road proposals are, by move (`RoadProposalLedger`).
    var proposalLedger: RoadProposalLedger?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    static let applicationID = 0x4A524E59

    enum Value { case text(String), data(Data), real(Double) }

    /// The database file, which `rowsSideBySide` opens again to read slices of a kind side by side.
    let fileURL: URL
    /// The key `opening` counted this connection under.
    private var openKey: String?

    /// `checkingBehind`: for a library already in the current format, SQLite's integrity check runs on
    /// a read-only connection and a thread of its own while this connection reads (`checkBehind`), and
    /// the caller confirms it (`confirmIntact`) before it hands on anything read. A read-only connection
    /// checks behind the same way; it writes nothing, so only what it hands on waits for the check.
    /// `holdCheck`: the check behind opening starts only when `releaseCheck()` is called, a write or `confirmIntact` waits for it, or
    /// `holdCheckSeconds` pass: reading the whole file does not compete with what the first screen reads from a cold drive.
    init(url: URL, create: Bool, readOnly: Bool = false, checkingBehind: Bool = false, holdCheck: Bool = false) throws {
        holdsCheck = holdCheck
        // TRAILBACK_OPEN_TRACE=1 prints where opening spends its time (ms) on standard error.
        let openTrace = ProcessInfo.processInfo.environment["TRAILBACK_OPEN_TRACE"] == "1"
        var openMark = DispatchTime.now().uptimeNanoseconds
        func mark(_ name: String) {
            guard openTrace else { return }
            let now = DispatchTime.now().uptimeNanoseconds
            FileHandle.standardError.write(Data("database.open \(name) \(Int((Double(now - openMark) / 1e6).rounded())) ms\n".utf8)); openMark = now
        }
        fileURL = url
        guard !create || !readOnly else { throw LibraryError.invalidLibrary(String(localized: "읽기 전용 연결로 보관함을 만들 수 없습니다.")) }
        let flags = (readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE) | SQLITE_OPEN_FULLMUTEX | (create ? SQLITE_OPEN_CREATE : 0)
        // The integrity check below reads every page one at a time: the files are read ahead side by
        // side first, so it finds them in memory.
        openKey = Self.opening(url, readingAhead: !create)
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            let reason = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open database"
            sqlite3_close(handle)
            handle = nil
            openKey.map(Self.closed); openKey = nil
            throw LibraryError.database(reason)
        }
        do {
            sqlite3_busy_timeout(handle, 5_000)
            SQLReadTrace.attach(to: handle)
            #if !canImport(Darwin)
            ClusteredReads.attach(to: handle, schema: "main", path: url.path)
            // SQLite keeps 2 MB of pages by itself, less than one statement of a big library reads, so the statements behind it asked
            // the drive for the same pages again. This much holds what opening a trip reads.
            try execute("PRAGMA main.cache_size=-65536")
            #endif
            if create {
                try execute("BEGIN IMMEDIATE")
                do {
                    try execute("CREATE TABLE sources (id TEXT PRIMARY KEY, path TEXT UNIQUE NOT NULL, payload BLOB NOT NULL)")
                    try execute("CREATE TABLE photos (id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES sources(id), path TEXT NOT NULL, payload BLOB NOT NULL, UNIQUE(source_id,path))")
                    try execute("PRAGMA application_id=\(Self.applicationID)")
                    try createTemporalSchema()
                    try execute("PRAGMA user_version=2")
                    try execute("COMMIT")
                } catch { try? execute("ROLLBACK"); throw error }
            } else {
                // A damaged file can fail the reading itself (not a database, or a damaged page) rather than the check.
                func readingDamaged() -> Bool { [SQLITE_NOTADB, SQLITE_CORRUPT].contains(sqlite3_errcode(handle) & 0xff) }
                let version: String?, applicationID: String?
                do { version = try scalar("PRAGMA user_version"); applicationID = try scalar("PRAGMA application_id") }
                catch where readingDamaged() { throw LibraryError.invalidLibrary(Self.damagedLibraryMessage(database: url)) }
                guard applicationID == String(Self.applicationID),
                      version == "2" || version == String(Self.currentFormat) || (!readOnly && version == "1") else {
                    throw LibraryError.invalidLibrary(String(localized: "Trailback 보관함이 아니거나 지원하지 않는 버전입니다. 올바른 보관함 또는 호환되는 Trailback 버전을 선택하세요."))
                }
                // A version-1 library is copied and migrated while it opens, so it is checked here first
                // as before; version 2 writes only in `raiseFormatIfAlreadyUsed`, which waits for the check.
                if !(checkingBehind && version != "1" && startCheckBehind()) {
                    let integrity: String?
                    do { integrity = try scalar("PRAGMA quick_check") }
                    catch where readingDamaged() { throw LibraryError.invalidLibrary(Self.damagedLibraryMessage(database: url)) }
                    guard integrity == "ok" else {
                        throw LibraryError.invalidLibrary(Self.damagedLibraryMessage(database: url))
                    }
                }
                // Check required tables before allowing the app to use this library.
                _ = try rows("SELECT payload FROM sources LIMIT 0")
                _ = try rows("SELECT payload FROM photos LIMIT 0")
                if version == "1" {
                    let folder = url.deletingLastPathComponent().appendingPathComponent("MigrationBackups")
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let backup = folder.appendingPathComponent("Archive-v1-\(UUID()).sqlite")
                    try self.backup(to: backup)
                    // The schema changes only after the copy has been reopened and found whole.
                    guard Self.backupIsIntact(at: backup, photos: try scalar("SELECT count(*) FROM photos"), sources: try scalar("SELECT count(*) FROM sources")) else {
                        throw LibraryError.invalidLibrary(String(localized: "이전 데이터베이스의 백업을 다시 열어 확인하지 못해 보관함 형식을 바꾸지 않았습니다. 드라이브 연결과 여유 공간을 확인한 뒤 다시 여세요."))
                    }
                    migrationBackupURL = backup
                    try execute("BEGIN IMMEDIATE")
                    do {
                        try createTemporalSchema()
                        try execute("PRAGMA user_version=2")
                        try execute("COMMIT")
                    } catch { try? execute("ROLLBACK"); throw error }
                }
                _ = try rows("SELECT payload FROM entities LIMIT 0")
                _ = try rows("SELECT payload FROM track_points LIMIT 0")
            }
            mark("schema checks")
            try execute("PRAGMA foreign_keys=ON")
            // Removing any record makes SQLite look for track points that name it as their source. Without
            // this index that look read every track point once for each record removed, so clearing some
            // thousands of road guesses took hours. A library made before the index gets it here.
            if !readOnly, (try? scalar("SELECT count(*) FROM main.sqlite_schema WHERE type='index' AND name='track_source'")) == "0" {
                try? execute(Self.trackSourceIndex)
            }
            mark("index")
            if !readOnly { try execute("PRAGMA synchronous=FULL") }
            // Road areas fetched for 동선 계산 live beside the library database, not in it: data that
            // can be fetched again never weighs on the copies and backups of the owner's records.
            let cacheURL = url.deletingLastPathComponent().appendingPathComponent(Self.roadCacheName)
            roadCacheURL = cacheURL
            if FileManager.default.fileExists(atPath: cacheURL.path) {
                // Reading a road cache left with a journal rolls it back: not beside a library its check
                // behind opening has not found intact, which would have been refused before the cache was read.
                if checkBehind != nil, ["-journal", "-wal"].contains(where: { FileManager.default.fileExists(atPath: cacheURL.path + $0) }) {
                    try confirmIntact()
                }
                attachRoadCache()
            }
            mark("road cache")
            // Off the Mac the mark's write lock waits for the integrity check that reads the whole file beside it (the journal
            // keeps a writer out while a reader holds the file), which put the check back in front of opening. The next write that
            // needs the mark raises it (`markCurrentFormat`), as when the mark could not be written here.
            #if canImport(Darwin)
            let marksNow = true
            #else
            let marksNow = !checksBehind
            formatMarkDeferred = checksBehind
            #endif
            if !create, !readOnly, marksNow, try scalar("PRAGMA main.user_version") == "2" { try raiseFormatIfAlreadyUsed() }
            mark("format mark")
        } catch {
            // Whatever failed, a library the check does not find intact is refused as the check
            // before it would have refused it.
            var thrown = error
            if checkBehind != nil { do { try confirmIntact() } catch let verdict { thrown = verdict } }
            sqlite3_close(handle)
            handle = nil
            openKey.map(Self.closed); openKey = nil
            throw thrown
        }
    }
    deinit {
        if case .running(let check) = checkBehind {
            sqlite3_interrupt(check.handle)
            check.done.wait()
            sqlite3_close(check.handle)
            Self.closed(check.key)
        }
        if handle != nil { sqlite3_close(handle) }
        openKey.map(Self.closed)
    }

    // MARK: Integrity check behind opening

    /// What SQLite's integrity check said, as opening reports it: a damaged file whether the check found
    /// damage or could not read the file for it, and any other failure with SQLite's message.
    enum IntegrityVerdict: Equatable, Sendable { case intact, damaged, failed(String) }
    private final class CheckBehind: @unchecked Sendable {
        let handle: OpaquePointer
        let key: String
        let done = DispatchSemaphore(value: 0)
        /// Signalled too, for a waiter that only watches the verdict and takes nothing from `done`.
        let observed = DispatchSemaphore(value: 0)
        /// Signalled to let a held check start.
        let gate = DispatchSemaphore(value: 0)
        /// Written by the check's thread before `done` is signalled, read only after.
        var verdict = IntegrityVerdict.failed("interrupted")
        init(handle: OpaquePointer, key: String) { self.handle = handle; self.key = key }
    }
    private enum CheckState { case running(CheckBehind), done(IntegrityVerdict) }
    /// nil while nothing waits on a check: none was run behind opening, or it found the library intact.
    private var checkBehind: CheckState?
    private var holdsCheck = false
    /// How long a held check waits for `releaseCheck()` before it starts anyway.
    static let holdCheckSeconds = 90.0
    /// Set off the Mac when opening left the format mark for after the check (`LibrarySession.raiseDeferredFormat`).
    private(set) var formatMarkDeferred = false
    /// Whether the check behind opening is still running unconfirmed.
    var checksBehind: Bool { if case .running = checkBehind { true } else { false } }

    /// `PRAGMA quick_check` on `handle`, read as `init` reads it on its own connection.
    static func integrityVerdict(of handle: OpaquePointer) -> IntegrityVerdict {
        var prepared: OpaquePointer?
        defer { sqlite3_finalize(prepared) }
        if sqlite3_prepare_v2(handle, "PRAGMA quick_check", -1, &prepared, nil) == SQLITE_OK, let prepared,
           sqlite3_step(prepared) == SQLITE_ROW, let text = sqlite3_column_text(prepared, 0) {
            return String(cString: text) == "ok" ? .intact : .damaged
        }
        if [SQLITE_NOTADB, SQLITE_CORRUPT].contains(sqlite3_errcode(handle) & 0xff) { return .damaged }
        return .failed(String(cString: sqlite3_errmsg(handle)))
    }

    /// Starts the same whole check `init` runs, on a read-only connection of its own read by a thread of
    /// its own; splitting it by table would skip what it checks across tables (free pages, orphans).
    /// False when that connection could not be opened, and the check is run in `init` instead. The
    /// connection is counted (`opening`) but not read ahead: this one already had the files read ahead.
    private func startCheckBehind() -> Bool {
        let key = Self.opening(fileURL)
        var opened: OpaquePointer?
        guard sqlite3_open_v2(fileURL.path, &opened, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let opened else {
            sqlite3_close(opened)
            Self.closed(key)
            return false
        }
        sqlite3_busy_timeout(opened, 5_000)
        let check = CheckBehind(handle: opened, key: key)
        checkBehind = .running(check)
        // The thread holds the check, not this connection, so letting go of the connection interrupts it.
        let hold = holdsCheck
        let thread = Thread {
            if hold { _ = check.gate.wait(timeout: .now() + Self.holdCheckSeconds) }
            check.verdict = Self.integrityVerdict(of: check.handle)
            check.done.signal()
            check.observed.signal(); check.observed.signal()
        }
        thread.qualityOfService = .userInitiated
        thread.start()
        return true
    }

    /// A function that blocks its caller until the check running behind opening has finished and says whether the library
    /// is intact; nil when none runs. It takes nothing from what `confirmIntact` waits on.
    /// Lets a check held at opening start now (no effect when none is held or it has started).
    func releaseCheck() { if case .running(let check) = checkBehind { check.gate.signal() } }

    func deferredCheckWaiter() -> (@Sendable () -> Bool)? {
        guard case .running(let check) = checkBehind else { return nil }
        return { check.observed.wait(); return check.verdict == .intact }
    }

    /// Waits for the check run behind opening, then throws what opening would have thrown when it did
    /// not find the library intact, again on every later call. Returns at once when no check was run.
    func confirmIntact() throws {
        if case .running(let check) = checkBehind {
            check.gate.signal()
            check.done.wait()
            sqlite3_close(check.handle)
            Self.closed(check.key)
            if RoutingTuning.verifies, let handle {
                // The same check on this connection; a failure to read for another reason (a lock) is not compared.
                let here = Self.integrityVerdict(of: handle)
                if case .failed = here {} else if case .failed = check.verdict {} else {
                    precondition(here == check.verdict, "The integrity check behind opening differs from one on the library's connection")
                }
            }
            checkBehind = check.verdict == .intact ? nil : .done(check.verdict)
        }
        switch checkBehind {
        case nil, .running, .done(.intact): return
        case .done(.damaged): throw LibraryError.invalidLibrary(Self.damagedLibraryMessage(database: fileURL))
        case .done(.failed(let reason)): throw LibraryError.database(reason)
        }
    }

    /// What to do when the database itself is damaged: the newest automatic copy when there is one.
    static func damagedLibraryMessage(database: URL) -> String {
        guard let copy = ArchiveSnapshots.newest(in: ArchiveSnapshots.folder(forDatabase: database)) else {
            return String(localized: "보관함 데이터가 손상되어 열 수 없습니다. 다른 위치에 만들어 둔 보관함 백업이 있다면 그 백업을 여세요.")
        }
        let copyName = copy.lastPathComponent
        return String(localized: "보관함 데이터가 손상되어 열 수 없습니다. Trailback가 보관함 안의 Snapshots 폴더에 자동으로 저장한 사본이 있습니다(가장 최근 사본: \(String(describing: copyName))). Trailback를 종료하고 Finder에서 보관함을 Control-클릭해 '패키지 내용 보기'를 연 다음, Archive.sqlite(Archive.sqlite-journal 파일이 있으면 그것도 함께)를 다른 곳으로 옮기고 이 사본을 복사해 이름을 Archive.sqlite로 바꾼 뒤 보관함을 다시 여세요.")
    }

    /// Version 3 of the library: some of its records rely on what versions before it do not read
    /// correctly — road area bytes kept in the road cache beside the database, or a trip marked as
    /// deleted. Those versions accept only version 2, so they refuse the library with their own
    /// message instead of losing its road areas or showing deleted trips again. This version opens both.
    static let currentFormat = 3

    /// Raises the library to `currentFormat`. Called inside the transaction that first writes
    /// something only it reads correctly, so the mark and the write are saved together.
    func markCurrentFormat() throws {
        guard isInTransaction else { throw LibraryError.database(String(localized: "보관함 형식은 저장 중에만 바꿉니다.")) }
        guard try scalar("PRAGMA main.user_version") == "2" else { return }
        try execute("PRAGMA main.user_version=\(Self.currentFormat)")
    }

    /// Marks a library this version already wrote in the newer format before it said so. Best effort:
    /// the mark matters only to older versions, so a damaged road cache, a full disk or a busy lock
    /// never keeps the library from opening. It stays at version 2, and the next write that needs
    /// the mark (moving road areas, fetching one, deleting a trip) raises it in its own transaction.
    /// Throws only what the check behind opening says of a library it does not find intact: the mark
    /// (BEGIN IMMEDIATE) waits for that check, and such a library is refused as the check before it would have.
    func raiseFormatIfAlreadyUsed() throws {
        do {
            guard try usesCurrentFormat() else { return }
            try execute("BEGIN IMMEDIATE")
            do { try markCurrentFormat(); try execute("COMMIT") } catch { try? execute("ROLLBACK"); throw error }
        } catch {
            try confirmIntact()
            Logger(subsystem: AppIdentity.logSubsystem, category: "library")
                .error("Library format not raised on opening: \(String(describing: error), privacy: .public)")
        }
    }

    /// Whether the library already holds what only `currentFormat` reads correctly. A road cache
    /// that cannot be read counts as absent here, as it does for `cachedNetworkIDs`.
    private func usesCurrentFormat() throws -> Bool {
        if hasRoadCache {
            do {
                if try scalar("SELECT EXISTS(SELECT 1 FROM cache.network_bytes)") == "1" { return true }
                if hasPackedRoads, try scalar("SELECT EXISTS(SELECT 1 FROM cache.network_packed)") == "1" { return true }
            } catch {
                Logger(subsystem: AppIdentity.logSubsystem, category: "library")
                    .error("Road cache unreadable: \(String(describing: error), privacy: .public)")
            }
        }
        return try scalar("""
            SELECT EXISTS(SELECT 1 FROM entities WHERE kind='tripRevision' AND json_valid(CAST(payload AS TEXT))
                          AND json_extract(CAST(payload AS TEXT),'$.removedAt') IS NOT NULL)
            """) == "1"
    }

    var isInTransaction: Bool { handle.map { sqlite3_get_autocommit($0) == 0 } ?? false }

    /// Reads the files through once, in slices side by side, only so that the system holds their bytes
    /// in memory for what reads them next; nothing read is kept or looked at, and a file that cannot be
    /// read is left to the reader that follows.
    /// A database too big to read ahead before the first screen is read through once in big blocks on its own low-priority thread
    /// instead (the first screen does not wait for it): the reads that follow, one 4 KB page at a time and each a round trip to a cold
    /// drive, then find the pages in the system's memory. Reads only, with no lock and nothing kept; `TRAILBACK_WARM=0` turns it off.
    static func warmInBackground(_ urls: [URL]) {
        guard ProcessInfo.processInfo.environment["TRAILBACK_WARM"] != "0" else { return }
        let roadCache = urls.first.map { $0.deletingLastPathComponent().appendingPathComponent(roadCacheName) }
        let all = urls + (roadCache.map { [$0] } ?? [])
        let thread = Thread {
            let block = 4 << 20
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: block, alignment: 16384)
            defer { buffer.deallocate() }
            for url in all {
                #if os(Windows)
                let file = systemOpen(url.path, O_RDONLY)
                #else
                let file = systemOpen(url.path, O_RDONLY | O_CLOEXEC)
                #endif
                guard file >= 0 else { continue }
                defer { systemClose(file) }
                var at = 0
                while true {
                    let read = systemPositionalRead(file, buffer, block, at)
                    guard read > 0 else { break }
                    at += read
                }
            }
        }
        thread.qualityOfService = .utility
        thread.start()
    }

    static func readAhead(_ urls: [URL]) {
        let slice = 8 << 20
        var slices: [(path: String, offset: Int)] = []
        for url in urls {
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int, size > 0 else { continue }
            slices += stride(from: 0, to: size, by: slice).map { (url.path, $0) }
        }
        guard RoutingTuning.workers > 1, slices.count > 1 else { return }
        #if !canImport(Darwin)
        // Off the Mac a library on a slow or removable drive can be several GB; reading it all before the
        // first screen only delays that screen (5.3 GB took the first minute on exFAT). Past this size
        // the reads that follow fetch what they need.
        guard slices.count * slice <= 1 << 30 else {
            // Only on Windows: closing a file drops every POSIX lock this process holds on it, and SQLite's connection has it open by then.
            #if os(Windows)
            warmInBackground(urls)
            #endif
            return
        }
        #endif
        _ = try? ParallelWork.orderedMap(slices, observesTask: false) { slice -> Void in
            #if os(Windows)
            let file = systemOpen(slice.path, O_RDONLY)
            #else
            let file = systemOpen(slice.path, O_RDONLY | O_CLOEXEC)
            #endif
            guard file >= 0 else { return }
            defer { systemClose(file) }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 1 << 20, alignment: 16384)
            defer { buffer.deallocate() }
            var at = slice.offset
            while at < slice.offset + (8 << 20) {
                let read = systemPositionalRead(file, buffer, 1 << 20, at)
                guard read > 0 else { break }
                at += read
            }
        }
    }

    /// The SQLite connections this process has open on each database file. Closing any descriptor of a
    /// file drops every POSIX lock the process holds on it, SQLite's among them, so the files are read
    /// ahead (`readAhead`, which opens and closes its own) only while no connection here has them open.
    private final class OpenConnections: @unchecked Sendable {
        let lock = NSLock()
        var counts: [String: Int] = [:]
    }
    private static let openConnections = OpenConnections()
    /// The file by its folder's identity and its name: the same whether or not the file exists yet,
    /// through any symlink or `/private` spelling, and while a folder above it is renamed.
    private static func connectionKey(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent().path
        var info = stat()
        guard stat(folder, &info) == 0 else { return url.standardizedFileURL.path }
        return "\(info.st_dev):\(info.st_ino)/\(url.lastPathComponent)"
    }
    /// Counts a connection about to be opened on `url`, under the key it returns for `closed`; when it
    /// is the only one and `readingAhead`, the database and its log are first read ahead, before any
    /// other connection here can open them.
    static func opening(_ url: URL, readingAhead: Bool = false) -> String {
        let key = connectionKey(url)
        openConnections.lock.lock(); defer { openConnections.lock.unlock() }
        if readingAhead, openConnections.counts[key, default: 0] == 0 {
            readAhead([url, URL(fileURLWithPath: url.path + "-wal")])
        }
        openConnections.counts[key, default: 0] += 1
        return key
    }
    /// Counts a connection counted by `opening` (under the key it returned) closed, or never opened.
    static func closed(_ key: String) {
        openConnections.lock.lock(); defer { openConnections.lock.unlock() }
        let left = openConnections.counts[key, default: 1] - 1
        openConnections.counts[key] = left > 0 ? left : nil
    }

    /// Decodes each row on its own: a row that cannot be read is left out and counted, so one
    /// damaged record does not keep the whole library from opening. Logged once per kind and count.
    /// Whole lists read again while their rows are as they were when last read: an analysis reads the
    /// photos, their clock history and the track many times between writes of other records, and
    /// decoding them again each time was most of its work. A list is kept only when nothing changed
    /// while it was read, and is compared with a fresh read under `RoutingTuning.verifies`.
    private var keptLists: [String: KeptList] = [:]
    private struct KeptList {
        var stamp: ListStamp
        var value: Any
        let unreadable: Int?
        /// For a list in the order rows are added: puts one more row at the end of the list, false
        /// when the row cannot be read.
        let extend: ((inout Any, Data) -> Bool)?
    }
    /// Rises with a statement of this connection that writes the rows of one kept list (`writtenList`).
    private var listEpochs: [String: UInt64] = [:]
    /// Rises with every other statement that may change what a read returns (see `writeEpoch`): one
    /// whose rows cannot be told apart, a ROLLBACK, attaching or detaching.
    private var unsortedEpoch: UInt64 = 0
    struct ListStamp: Equatable {
        let main: Int64
        let unsorted: UInt64
        let list: UInt64
    }
    private func listStamp(_ list: String) throws -> ListStamp {
        ListStamp(main: try cacheStamp().main, unsorted: unsortedEpoch, list: listEpochs[list, default: 0])
    }
    /// `list` names the rows read (`writtenList`); `kind` the kind whose unreadable rows `read` counts
    /// (`unreadableRows`), counted again for a kept list.
    /// `inAddedOrder`: the list is in the order its rows were added (by rowid), so a row added to it
    /// (`keepAdded`) joins the kept list at its end instead of letting it go.
    /// `sortedBy`: the list is in this order of its rows' columns, so rows added to it wait beside it
    /// and are merged into it in that order when it is read next.
    func kept<T: Decodable & Equatable>(_ list: String, as type: T.Type, kind: String, inAddedOrder: Bool = false,
                                        sortedBy order: ((T, T) -> Bool)? = nil, _ read: () throws -> [T]) throws -> [T] {
        let key = "\(list) \(T.self)"
        guard RoutingTuning.keepsReads, let before = try? listStamp(list) else { return try read() }
        if let order, keptLists[key]?.stamp == before, keptLists[key]?.value is Waiting<T>,
           var entry = keptLists.removeValue(forKey: key), var waiting = entry.value as? Waiting<T> {
            entry.value = ()
            entry.value = Self.merged(&waiting.list, waiting.added.sorted(by: order), by: order)
            keptLists[key] = entry
        }
        if let entry = keptLists[key], entry.stamp == before, let value = entry.value as? [T] {
            if RoutingTuning.verifies {
                let fresh = try read()
                precondition(fresh == value && unreadableRows[kind] == entry.unreadable, "A kept list (\(key)) differs from the library")
            }
            unreadableRows[kind] = entry.unreadable
            return value
        }
        keptLists[key] = nil
        let value = try read()
        if let after = try? listStamp(list), after == before {
            let extend: ((inout Any, Data) -> Bool)? = inAddedOrder ? { value, row in
                guard var list = value as? [T], let added = try? Self.decodeRow(T.self, with: JSONDecoder(), row) else { return false }
                value = ()  // the list's only holder now, so the row is added in place
                list.append(added)
                value = list
                return true
            } : order == nil ? nil : { value, row in
                guard let added = try? Self.decodeRow(T.self, with: JSONDecoder(), row) else { return false }
                if var waiting = value as? Waiting<T> {
                    value = ()
                    waiting.added.append(added)
                    value = waiting
                } else if let list = value as? [T] {
                    value = ()
                    value = Waiting(list: list, added: [added])
                } else { return false }
                return true
            }
            keptLists[key] = KeptList(stamp: before, value: value, unreadable: unreadableRows[kind], extend: extend)
        }
        return value
    }

    /// A kept list in its order with the rows added since it was read, not yet merged into it.
    private struct Waiting<T> {
        var list: [T]
        var added: [T]
    }
    /// Both lists in `order` as one; of two rows neither before the other, the one of `list` first.
    static func merged<T>(_ list: inout [T], _ added: [T], by order: (T, T) -> Bool) -> [T] {
        var result: [T] = []
        result.reserveCapacity(list.count + added.count)
        var i = 0, j = 0
        while i < list.count, j < added.count {
            if order(added[j], list[i]) { result.append(added[j]); j += 1 } else { result.append(list[i]); i += 1 }
        }
        result.append(contentsOf: list[i...])
        result.append(contentsOf: added[j...])
        list = []
        return result
    }

    /// After a row of `list` was added by the one statement since the kept lists of it were read: each
    /// such list kept in the order rows are added takes the row at its end; any other lets it go.
    private func keepAdded(_ list: String, row: Data) {
        let prefix = list + " "
        // The keys apart from the dictionary, which holds the only reference to each list while it grows.
        for key in keptLists.keys.filter({ $0.hasPrefix(prefix) }) {
            guard var entry = keptLists.removeValue(forKey: key), entry.stamp.unsorted == unsortedEpoch,
                  entry.stamp.list &+ 1 == listEpochs[list, default: 0], let extend = entry.extend else { continue }
            var value = entry.value
            entry.value = ()
            guard extend(&value, row) else { continue }
            entry.value = value
            entry.stamp = ListStamp(main: entry.stamp.main, unsorted: unsortedEpoch, list: listEpochs[list, default: 0])
            keptLists[key] = entry
        }
    }

    /// The kept list whose rows a writing statement changes: "photos", "track_points" or
    /// "entities <kind>"; another table's name for rows no list is read from; nil when it cannot be told.
    static func writtenList(_ sql: String, _ values: [Value]) -> String? {
        let words = sql.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "(" }).prefix(6).map(String.init)
        guard let verb = words.first else { return nil }
        let table: String?
        switch verb {
        case "insert", "replace": table = words.firstIndex(of: "into").flatMap { words.indices.contains($0 + 1) ? words[$0 + 1] : nil }
        case "delete": table = words.count > 2 && words[1] == "from" ? words[2] : nil
        case "update": table = words.count > 1 && words[1] != "or" ? words[1] : nil
        default: table = nil
        }
        guard let table else { return nil }
        guard table == "entities" || table == "main.entities" else { return table.hasPrefix("main.") ? String(table.dropFirst(5)) : table }
        return entityKind(sql, values).map { "entities \($0)" }
    }
    /// The one kind an `entities` statement writes: a `kind='…'`, a `kind=?` (its value), or the kind
    /// column of `INSERT INTO entities(id,kind,payload) VALUES(?,?,?)`; nil otherwise.
    private static func entityKind(_ sql: String, _ values: [Value]) -> String? {
        if sql.hasPrefix(addsRecord), values.count == 3, case .text(let kind) = values[1] { return kind }
        guard sql.lowercased().components(separatedBy: "kind").count == 2,
              let range = sql.range(of: #"\+?kind\s*=\s*('[^']*'|\?)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        if sql[range].hasSuffix("'"), let quote = sql[range].firstIndex(of: "'") { return String(sql[sql.index(after: quote)..<sql.index(before: range.upperBound)]) }
        let index = sql[..<range.lowerBound].filter { $0 == "?" }.count
        guard values.indices.contains(index), case .text(let kind) = values[index] else { return nil }
        return kind
    }
    private func noteWrite(_ sql: String, _ values: [Value]) {
        if let list = Self.writtenList(sql, values) { listEpochs[list, default: 0] &+= 1 } else { unsortedEpoch &+= 1 }
    }

    func decodeReadable<T: Decodable>(_ rows: [Data], as type: T.Type, kind: String) -> [T] {
        // In parts of rows in order, each with its own decoder; the parts are joined in their order and
        // the first failure is the first row in order that failed, as one pass over the rows gives.
        let parts = (try? ParallelWork.orderedMap(Self.decodingParts(rows), observesTask: false) { range -> (values: [T], failures: Int, first: (any Error)?) in
            let decoder = JSONDecoder()
            var failures = 0, first: (any Error)?
            let values = rows[range].compactMap { row -> T? in
                do { return try Self.decodeRow(T.self, with: decoder, row) } catch { failures += 1; first = first ?? error; return nil }
            }
            return (values, failures, first)
        }) ?? [Self.decodeReadablePart(rows, as: T.self)]
        let values = parts.flatMap(\.values)
        let failures = parts.reduce(0) { $0 + $1.failures }, first = parts.lazy.compactMap(\.first).first
        unreadableRows[kind] = failures == 0 ? nil : failures
        if failures > 0, loggedUnreadable[kind] != failures {
            loggedUnreadable[kind] = failures
            Logger(subsystem: AppIdentity.logSubsystem, category: "library")
                .error("Skipped \(failures) unreadable \(kind, privacy: .public) records: \(String(describing: first), privacy: .public)")
        }
        return values
    }

    private static func decodeReadablePart<T: Decodable>(_ rows: [Data], as type: T.Type) -> (values: [T], failures: Int, first: (any Error)?) {
        let decoder = JSONDecoder()
        var failures = 0, first: (any Error)?
        let values = rows.compactMap { row -> T? in
            do { return try Self.decodeRow(T.self, with: decoder, row) } catch { failures += 1; first = first ?? error; return nil }
        }
        return (values, failures, first)
    }

    /// Every row decoded, in order; the error of the first row in order that cannot be read is thrown,
    /// as `rows.map { try decoder.decode(...) }` throws it.
    func decodeAll<T: Decodable>(_ rows: [Data], as type: T.Type) throws -> [T] {
        try Self.decodeRows(rows, as: type)
    }

    /// `decodeAll` for rows already read, on up to `width` threads.
    static func decodeRows<T: Decodable>(_ rows: [Data], as type: T.Type, width: Int = RoutingTuning.workers) throws -> [T] {
        try ParallelWork.orderedMap(decodingParts(rows), width: width, observesTask: false) { range -> [T] in
            let decoder = JSONDecoder()
            // A road proposal keeps its row and decodes its roads when they are first asked (`LazyRoadOptions`).
            let lazyRoads = T.self == RoadRouteProposal.self
            return try rows[range].map { row in
                if lazyRoads { decoder.userInfo[.proposalRow] = row }
                return try Self.decodeRow(T.self, with: decoder, row)
            }
        }.flatMap { $0 }
    }

    /// Each row decoded, or nil where it cannot be read, in order, on up to `width` threads: what
    /// `rows.map { try? decoder.decode(...) }` gives.
    static func decodeEachRow<T: Decodable>(_ rows: [Data], as type: T.Type, width: Int = RoutingTuning.workers) -> [T?] {
        (try? ParallelWork.orderedMap(decodingParts(rows), width: width, observesTask: false) { range -> [T?] in
            let decoder = JSONDecoder()
            return rows[range].map { try? Self.decodeRow(T.self, with: decoder, $0) }
        }.flatMap { $0 }) ?? rows.map { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// Consecutive ranges of rows to decode in parallel: by count, or by size when a few rows are large
    /// (a trip's analysis is megabytes), so that they too are shared; ranges of about equal bytes, at
    /// least `perPartBytes` each.
    static func decodingParts(_ rows: [Data], perPartBytes: Int = 1 << 20) -> [Range<Int>] {
        let byCount = decodingParts(rows.count)
        let total = rows.reduce(0) { $0 + $1.count }
        let parts = min(RoutingTuning.workers * 4, rows.count, total / perPartBytes)
        guard parts > byCount.count else { return byCount }
        var ranges: [Range<Int>] = [], start = 0, bytes = 0
        for (index, row) in rows.enumerated() {
            bytes += row.count
            // Close a range once the bytes so far reach its share of the whole.
            if bytes * parts >= total * (ranges.count + 1), index + 1 < rows.count {
                ranges.append(start..<index + 1); start = index + 1
            }
        }
        ranges.append(start..<rows.count)
        return ranges
    }

    /// Consecutive ranges of rows to decode in parallel: one range for a short read.
    /// Ranges of `count` items for workers: one when the items are too few to share, otherwise
    /// at least `perPart` items each (fewer for work that costs more per item).
    static func decodingParts(_ count: Int, perPart: Int = 128) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let parts = count < perPart * 4 ? 1 : min(RoutingTuning.workers * 4, count / perPart)
        let size = (count + parts - 1) / parts
        return stride(from: 0, to: count, by: size).map { $0..<min($0 + size, count) }
    }

    struct ReadSnapshot: Equatable {
        let ownChanges: Int64
        let otherCommits: Int64
    }

    /// Only comparable on this connection. Pin this transaction's snapshot first,
    /// then read SQLite's version for other connections and its own mutation count.
    func readSnapshot() throws -> ReadSnapshot {
        guard let handle, sqlite3_get_autocommit(handle) == 0 else { throw failure() }
        _ = try scalar("SELECT count(*) FROM main.sqlite_schema")
        guard sqlite3_txn_state(handle, "main") == SQLITE_TXN_READ,
              let value = try scalar("PRAGMA main.data_version"), let version = Int64(value) else { throw failure() }
        return ReadSnapshot(ownChanges: sqlite3_total_changes64(handle), otherCommits: version)
    }

    // MARK: What has changed

    /// Rises with every statement of this connection that may change what a read returns: any write,
    /// a ROLLBACK (whatever was read inside the transaction it undoes no longer holds), and attaching or
    /// detaching the road cache. A row added to an append-only kind (`appendOnlyKinds`) does not raise
    /// it: no read kept by `cacheStamp()` reads those kinds, except the road proposal ledger, which
    /// takes the added row in itself.
    private(set) var writeEpoch: UInt64 = 0
    /// Called before a statement that changes anything but the machine readings of photos (`LibraryContentToken`).
    var onContentWrite: (() -> Void)?
    /// Rises with a change to the machine readings of photos (`readingKinds`) that a background reader keeps adding
    /// while a trip's routes are worked out. A kept read that is not made from them (a trip's workspace, the location
    /// records, the road datasets) leaves it out (`cacheStamp(ignoringReadings:)`) and so stands through those writes.
    private(set) var readingEpoch: UInt64 = 0
    /// Rises with every statement of this connection that may change the bytes the road datasets are kept as
    /// (`networkBytesStamp`): anything but a plain write to the records and track points, which hold no road bytes.
    private(set) var networkBytesEpoch: UInt64 = 0
    /// Kinds of records the local model's readings are kept in, replaced one photo at a time.
    static let readingKinds: Set<String> = ["photoScene", "localAIReading", "flightScreenReading", "landmarkVisitCheck"]
    /// Kinds whose rows are only ever added and that no kept read (a trip's workspace, the location
    /// records, the road datasets) is made from: a road proposal, an answered map area.
    static let appendOnlyKinds: Set<String> = ["roadProposal", "osmAreaRequest"]

    /// The state of the library as this connection sees it: other connections' commits to the database
    /// and to the road cache, and this connection's own changes. Two equal stamps read the same rows.
    /// Inside a transaction the snapshot is pinned first, as `readSnapshot()` does.
    struct CacheStamp: Equatable, Sendable {
        let main: Int64
        let cache: Int64?
        let epoch: UInt64
        let readings: UInt64
    }
    /// `ignoringReadings`: for a read that is not made from the model's readings of photos (`readingKinds`).
    func cacheStamp(ignoringReadings: Bool = false) throws -> CacheStamp {
        if isInTransaction {
            _ = try scalar("SELECT count(*) FROM main.sqlite_schema")
            if hasRoadCache { _ = try scalar("SELECT count(*) FROM cache.sqlite_schema") }
        }
        guard let main = try scalar("PRAGMA main.data_version").flatMap(Int64.init) else { throw failure() }
        let cache = hasRoadCache ? try scalar("PRAGMA cache.data_version").flatMap(Int64.init) : nil
        return CacheStamp(main: main, cache: cache, epoch: writeEpoch, readings: ignoringReadings ? 0 : readingEpoch)
    }

    /// The state a check of road dataset bytes against their digest holds for: other connections' commits to the
    /// database and the road cache, and this connection's own statements that may touch the bytes (`networkBytesEpoch`).
    /// The records a calculation saves while it runs (an analysis, a route, a ride) leave it as it is.
    func networkBytesStamp() throws -> CacheStamp {
        let base = try cacheStamp(ignoringReadings: true)
        return CacheStamp(main: base.main, cache: base.cache, epoch: networkBytesEpoch, readings: 0)
    }

    private static let recordWrites = ["INSERT INTO ENTITIES", "INSERT OR REPLACE INTO ENTITIES", "UPDATE ENTITIES", "DELETE FROM ENTITIES",
                                       "INSERT INTO TRACK_POINTS", "DELETE FROM TRACK_POINTS"]
    /// Whether a statement that changes what a read returns may change road dataset bytes: all but a write to
    /// the records or track points that names neither the retained raw bytes nor a road cache table.
    static func mayChangeNetworkBytes(_ sql: String) -> Bool {
        let text = sql.drop { $0.isWhitespace }.uppercased()
        guard recordWrites.contains(where: { text.hasPrefix($0) }) else { return true }
        return text.contains("EVIDENCE_RAW") || text.contains("NETWORK") || text.contains("CACHE.")
    }

    /// Whether running this prepared statement may change what a read returns (see `writeEpoch`).
    private func changesReads(_ prepared: OpaquePointer, _ sql: String) -> Bool {
        let head = sql.drop { $0.isWhitespace }.prefix(8).uppercased()
        if head.hasPrefix("ROLLBACK") || head.hasPrefix("ATTACH") || head.hasPrefix("DETACH") { return true }
        // BEGIN IMMEDIATE takes the write lock (SQLite does not call it read-only) but changes no row;
        // what a transaction writes is counted statement by statement.
        if head.hasPrefix("BEGIN") || head.hasPrefix("COMMIT") || head.hasPrefix("END") { return false }
        return sqlite3_stmt_readonly(prepared) == 0
    }

    /// Whether this statement only adds or removes a record of a reading kind (`readingKinds`).
    private static func writesOnlyReadings(_ sql: String, _ values: [Value]) -> Bool {
        let head = sql.drop { $0.isWhitespace }.prefix(20).uppercased()
        guard head.hasPrefix("INSERT INTO ENTITIES") || head.hasPrefix("DELETE FROM ENTITIES") else { return false }
        if readingKinds.contains(where: { sql.contains("'\($0)'") }) { return true }
        return values.contains { if case .text(let text) = $0 { return readingKinds.contains(text) } else { return false } }
    }

    private func statement(_ sql: String, _ values: [Value], appendOnly: Bool = false) throws -> OpaquePointer {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
        // Nothing is written to a library (BEGIN IMMEDIATE included) before its check behind opening
        // found it intact: SQLite's own read-only flag, not `changesReads`, which lets BEGIN through.
        if checkBehind != nil, sqlite3_stmt_readonly(prepared) == 0 {
            do { try confirmIntact() } catch { sqlite3_finalize(prepared); throw error }
        }
        if changesReads(prepared, sql) {
            noteWrite(sql, values)
            if Self.mayChangeNetworkBytes(sql) { networkBytesEpoch &+= 1 }
            let onlyReadings = Self.writesOnlyReadings(sql, values)
            // Before the statement runs, so a stop in between leaves the mark gone, never stale (`LibraryContentToken`).
            if !onlyReadings { onContentWrite?() }
            if !appendOnly { if onlyReadings { readingEpoch &+= 1 } else { writeEpoch &+= 1 } }
        }
        for (index, value) in values.enumerated() {
            let result: Int32
            switch value {
            case .text(let string): result = sqlite3_bind_text(prepared, Int32(index + 1), string, -1, transient)
            case .real(let value): result = sqlite3_bind_double(prepared, Int32(index + 1), value)
            case .data(let data): result = data.withUnsafeBytes { sqlite3_bind_blob(prepared, Int32(index + 1), $0.baseAddress, Int32(data.count), transient) }
            }
            guard result == SQLITE_OK else { sqlite3_finalize(prepared); throw failure() }
        }
        return prepared
    }

    func execute(_ sql: String, _ values: [Value] = []) throws {
        try execute(sql, values, appendOnly: false)
    }
    /// `appendOnly`: the statement adds a row of an append-only kind and nothing else (see `writeEpoch`).
    func execute(_ sql: String, _ values: [Value], appendOnly: Bool) throws {
        let prepared = try statement(sql, values, appendOnly: appendOnly)
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_step(prepared) == SQLITE_DONE else { throw failure() }
        // A new rowid is above every row there is: the added record comes last in rowid order.
        if !keptLists.isEmpty, sql.hasPrefix(Self.addsRecord), let list = Self.writtenList(sql, values), case .data(let row) = values[2] {
            keepAdded(list, row: row)
        } else if !keptLists.isEmpty, sql == Self.addsTrackPoint, values.count == 4, case .data(let row) = values[3] {
            keepAdded("track_points", row: row)
        }
    }
    /// The statement a track point is added with.
    static let addsTrackPoint = "INSERT INTO track_points(id,source_id,time,payload) VALUES(?,?,?,?)"
    /// The statement `insert(_:id:kind:)` adds a record with.
    static let addsRecord = "INSERT INTO entities(id,kind,payload) VALUES(?,?,?)"
    var lastInsertRowID: Int64 { handle.map { sqlite3_last_insert_rowid($0) } ?? 0 }

    func scalar(_ sql: String, _ values: [Value] = []) throws -> String? {
        let prepared = try statement(sql, values)
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_step(prepared) == SQLITE_ROW, let text = sqlite3_column_text(prepared, 0) else { throw failure() }
        return String(cString: text)
    }

    /// Each scene record's photo id and setting as SQLite reads them from the record (nil where it holds none), in saved order.
    /// `ids`: only the records of these photos (a scene is saved under its photo's id), found through the id index, so the
    /// records of the library's other photos are not read.
    func photoSceneSettings(ids: Set<UUID>? = nil) throws -> [(photoID: UUID?, setting: String?)] {
        let fields = "json_extract(CAST(payload AS TEXT),'$.photoID'), json_extract(CAST(payload AS TEXT),'$.setting')"
        let prepared: OpaquePointer
        if let ids {
            guard !ids.isEmpty else { return [] }
            let list = String(decoding: try JSONEncoder().encode(ids.map(\.uuidString)), as: UTF8.self)
            prepared = try statement("SELECT \(fields) FROM entities WHERE id IN (SELECT value FROM json_each(?)) AND +kind='photoScene' ORDER BY rowid", [.text(list)])
        } else {
            prepared = try statement("SELECT \(fields) FROM entities WHERE kind='photoScene' ORDER BY rowid", [])
        }
        defer { sqlite3_finalize(prepared) }
        var result: [(photoID: UUID?, setting: String?)] = []
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW:
                func text(_ column: Int32) -> String? {
                    guard sqlite3_column_type(prepared, column) == SQLITE_TEXT, let value = sqlite3_column_text(prepared, column) else { return nil }
                    return String(cString: value)
                }
                result.append((text(0).flatMap { UUID(uuidString: $0) }, text(1)))
            case SQLITE_DONE: return result
            default: throw failure()
            }
        }
    }
    /// The newest saved revision of each of these journal records, as `JournalSnapshot.revision(for:)` finds it among all of them
    /// (the last one saved), read without looking inside the older ones, which a day's record keeps by the dozen.
    func latestJournalRevisions(journalIDs: Set<UUID>) throws -> [JournalRevision] {
        guard !journalIDs.isEmpty else { return [] }
        let ids = String(decoding: try JSONEncoder().encode(journalIDs.map(\.uuidString)), as: UTF8.self)
        let rows = try rows("""
            SELECT payload FROM entities WHERE rowid IN (
                SELECT max(rowid) FROM entities WHERE kind='journalRevision'
                    AND json_extract(CAST(payload AS TEXT),'$.journalID') IN (SELECT value FROM json_each(?1))
                GROUP BY json_extract(CAST(payload AS TEXT),'$.journalID')) ORDER BY rowid
            """, [.text(ids)])
        return try decodeAll(rows, as: JournalRevision.self)
    }
    /// The records of `kind` that name no trip SQLite can read (not JSON, or no `tripID`): a per-trip read cannot tell whose they
    /// are, so the full read's answer for them (an error where one cannot be decoded) must still be given.
    private func rowsNamingNoTrip(kind: String) throws -> [Data] {
        try rows("""
            SELECT payload FROM entities WHERE kind=?1 AND CASE WHEN json_valid(CAST(payload AS TEXT))
                THEN json_type(CAST(payload AS TEXT),'$.tripID') IS NULL ELSE 1 END
            """, [.text(kind)])
    }
    /// The rows of `kind` saved for one trip, in saved order, found by the `tripID` in each record without reading the others
    /// (the library keeps every trip's records of a kind together). `newestOnly`: just the last of them. Nil where SQLite cannot
    /// read a record (a damaged one: it stops the read), so that the caller reads every row as before.
    func rowsOfTrip(kind: String, tripID: UUID, newestOnly: Bool = false) -> [Data]? {
        let sql = """
            SELECT payload FROM entities WHERE kind=?1 AND upper(json_extract(CAST(payload AS TEXT),'$.tripID'))=?2 ORDER BY rowid\(newestOnly ? " DESC LIMIT 1" : "")
            """
        // SQLite stops with an error at a record that is not JSON, and a record naming no trip may be one the full read fails
        // on: either sends the caller to the full read.
        guard (try? rowsNamingNoTrip(kind: kind))?.isEmpty == true else { return nil }
        return try? rows(sql, [.text(kind), .text(tripID.uuidString)])
    }
    /// Every record of `kind` that names this trip (`tripID` in its JSON), in saved order: what `entities(kind).filter { $0.tripID == tripID }`
    /// gives, with only those rows decoded, not every trip's. For the kinds that are read whole, not row by row (`kindsReadPerRow`).
    func entities<T: Decodable>(_ kind: String, tripID: UUID, as type: T.Type) throws -> [T] {
        let rows = try rows("SELECT payload FROM entities WHERE kind=?1 AND upper(json_extract(CAST(payload AS TEXT),'$.tripID'))=?2 ORDER BY rowid",
                            [.text(kind), .text(tripID.uuidString.uppercased())])
        // A record naming no trip is decoded as the full read decodes it, so a damaged one still fails the read.
        _ = try decodeAll(try rowsNamingNoTrip(kind: kind), as: type)
        return try decodeAll(rows, as: type)
    }
    /// The newest record of `kind` that names this trip (`tripID` in its JSON): what `entities(kind).last { $0.tripID == tripID }` finds,
    /// with only that one record decoded, not every trip's every revision of it.
    func lastEntity<T: Decodable>(_ kind: String, tripID: UUID, as type: T.Type) throws -> T? {
        let rows = try rows("SELECT payload FROM entities WHERE kind=?1 AND upper(json_extract(CAST(payload AS TEXT),'$.tripID'))=?2 ORDER BY rowid DESC LIMIT 1",
                            [.text(kind), .text(tripID.uuidString.uppercased())])
        _ = try decodeAll(try rowsNamingNoTrip(kind: kind), as: type)
        guard let row = rows.first else { return nil }
        return try Self.decodeRow(T.self, with: JSONDecoder(), row)
    }
    func rows(_ sql: String, _ values: [Value] = []) throws -> [Data] {
        let prepared = try statement(sql, values)
        defer { sqlite3_finalize(prepared) }
        var result: [Data] = []
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW:
                guard let blob = sqlite3_column_blob(prepared, 0) else { throw LibraryError.database("Missing record data") }
                result.append(Data(bytes: blob, count: Int(sqlite3_column_bytes(prepared, 0))))
            case SQLITE_DONE: return result
            default: throw failure()
            }
        }
    }

    /// `rows(sql(""), values)` for a read of rows of `kind` in rowid order, read by several read-only
    /// connections side by side, each over one slice of the kind's rows, and put back in order. `sql`
    /// puts the slice it is given (`" AND rowid <= …"`) into its WHERE clause after `kind`, and must
    /// read nothing a fresh connection could not see. Inside a transaction the slices are read only
    /// while it has written nothing and holds the database's shared lock, which a rollback journal
    /// gives: no other connection can commit until it ends, so the others read what it reads.
    /// Read as one statement, as before, otherwise, for a kind of few rows, when a slice cannot be
    /// read at once, or when another connection committed while the slices were being read.
    func rowsSideBySide(kind: String, _ sql: (String) -> String, _ values: [Value]) throws -> [Data] {
        func plain() throws -> [Data] { try rows(sql(""), values) }
        let width = RoutingTuning.workers
        guard width > 1, try othersReadWhatThisReads() else { return try plain() }
        guard let before = try scalar("PRAGMA data_version"),
              let count = try scalar("SELECT count(*) FROM entities WHERE kind=?", [.text(kind)]).flatMap(Int.init),
              count >= 4096 else { return try plain() }
        let parts = min(width, count / 2048)
        // The rowid each slice but the last ends at.
        // Rows another connection removed meanwhile can leave a boundary with no row: read as one statement.
        var ends: [Int64] = []
        do {
            for part in 1..<parts {
                guard let end = try scalar("SELECT rowid FROM entities WHERE kind=? ORDER BY rowid LIMIT 1 OFFSET \(part * count / parts - 1)",
                    [.text(kind)]).flatMap(Int64.init) else { return try plain() }
                ends.append(end)
            }
        } catch { return try plain() }
        let slices = (0...ends.count).map { part in
            (part > 0 ? " AND rowid > \(ends[part - 1])" : "") + (part < ends.count ? " AND rowid <= \(ends[part])" : "")
        }
        let url = fileURL
        let read: [[Data]]
        do {
            read = try ParallelWork.orderedMap(slices, width: slices.count, observesTask: false) { slice in
                try Self.readOnlyRows(at: url, sql(slice), values)
            }
        } catch { return try plain() }
        // Another connection's commit meanwhile may have changed what one slice or another saw.
        guard try scalar("PRAGMA data_version") == before else { return try plain() }
        return read.flatMap { $0 }
    }

    /// A read for `foldSideBySide`. `sql` puts the slice it is given (`" AND rowid > … AND rowid <= …"`)
    /// into its outer WHERE clause, and reads its first two columns as `forEachRow` does. `rowids`, when
    /// given, lists the rowids of the rows `sql` reads in rowid order, each with a weight (its bytes, say)
    /// in a second column, cheaply; without it the read is not cut into slices.
    struct SlicedRead {
        let sql: (String) -> String
        var values: [Value] = []
        var rowids: String?
    }

    /// For each read, `fold` (given the read's index) over every row of `forEachRow(read.sql(""), read.values)`, starting from
    /// `start`: one value for each slice of the read, in rowid order of the slices. The reads, and the
    /// slices of a read, are read side by side on read-only connections of their own, on up to `width`
    /// threads; `fold` runs on those threads and must use only what it is given. Read as `forEachRow`
    /// reads, one statement after another into one value per read, when `width` is 1, inside a transaction
    /// whose writes others cannot read, when a slice cannot be read at once, or when another connection
    /// committed while the slices were read. Callers join the slice values in a way that does not depend
    /// on where the slices were cut.
    func foldSideBySide<Part>(_ reads: [SlicedRead], width: Int = RoutingTuning.workers, start: Part,
                              _ fold: (inout Part, _ read: Int, String, Data) -> Void) throws -> [[Part]] {
        func plain() throws -> [[Part]] {
            try reads.enumerated().map { index, read in
                var part = start
                try forEachRow(read.sql(""), read.values) { fold(&part, index, $0, $1) }
                return [part]
            }
        }
        guard width > 1, try othersReadWhatThisReads(), let before = try scalar("PRAGMA data_version") else { return try plain() }
        var work: [(read: Int, slice: String)] = []
        do {
            for (index, read) in reads.enumerated() {
                let ends = try read.rowids.map { try sliceEnds($0, parts: width) } ?? []
                work += (0...ends.count).map { part in
                    (index, (part > 0 ? " AND rowid > \(ends[part - 1])" : "") + (part < ends.count ? " AND rowid <= \(ends[part])" : ""))
                }
            }
        } catch { return try plain() }
        let url = fileURL
        let folded: [Part]
        do {
            folded = try ParallelWork.orderedMap(work, width: width, observesTask: false) { item -> Part in
                var part = start
                let read = reads[item.read]
                _ = try Self.readOnlyRows(at: url, read.sql(item.slice), read.values) { prepared in
                    let id = sqlite3_column_text(prepared, 0).map { String(cString: $0) } ?? ""
                    let count = Int(sqlite3_column_bytes(prepared, 1))
                    fold(&part, item.read, id, sqlite3_column_blob(prepared, 1).map { Data(bytes: $0, count: count) } ?? Data())
                }
                return part
            }
        } catch { return try plain() }
        guard try scalar("PRAGMA data_version") == before else { return try plain() }
        return reads.indices.map { index in zip(work, folded).filter { $0.0.read == index }.map(\.1) }
    }

    /// The rowids each slice but the last of `rowids` (rowid, weight; in rowid order) ends at, for up to
    /// `parts` slices of about equal weight.
    private func sliceEnds(_ rowids: String, parts: Int) throws -> [Int64] {
        var rows: [(rowid: Int64, weight: Int64)] = []
        let prepared = try statement(rowids, [])
        defer { sqlite3_finalize(prepared) }
        loop: while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW: rows.append((sqlite3_column_int64(prepared, 0), max(1, sqlite3_column_int64(prepared, 1))))
            case SQLITE_DONE: break loop
            default: throw failure()
            }
        }
        let total = rows.reduce(Int64(0)) { $0 + $1.weight }
        let parts = Int64(min(parts, rows.count))
        guard parts > 1 else { return [] }
        var ends: [Int64] = [], sum: Int64 = 0
        for (index, row) in rows.enumerated() where index + 1 < rows.count {
            sum += row.weight
            // Close a slice once the weight so far reaches its share of the whole.
            if sum * parts >= total * Int64(ends.count + 1) { ends.append(row.rowid) }
            if ends.count + 1 == parts { break }
        }
        return ends
    }

    /// Whether connections of their own opened now read what this one reads until it next writes:
    /// outside a transaction, or inside one that has written nothing and holds the shared lock of a
    /// rollback journal, which lets no other connection commit until it ends.
    private func othersReadWhatThisReads() throws -> Bool {
        guard let handle, isInTransaction else { return true }
        guard sqlite3_txn_state(handle, "main") != SQLITE_TXN_WRITE,
              let journal = journalMode(), ["delete", "truncate", "persist"].contains(journal) else { return false }
        // A transaction begun but not yet read from takes the shared lock now.
        _ = try scalar("SELECT count(*) FROM main.sqlite_schema")
        return sqlite3_txn_state(handle, "main") == SQLITE_TXN_READ
    }

    /// `rows("SELECT payload FROM \(table) ORDER BY \(order)")`, with the payloads read by several
    /// read-only connections side by side, each over one rowid slice of the table, while this one
    /// reads the rowids in `order`; the payloads are then put in that order. `order` must order every
    /// row the way the plain read does: ties left to the scan come out in rowid order there, so it
    /// ends in a unique column or in `rowid`. Read as one statement, as before, for a table of a short
    /// rowid span, when a slice cannot be read at once, or when anything changed while the slices were read.
    func orderedPayloadsSideBySide(table: String, order: String) throws -> [Data] {
        func plain() throws -> [Data] { try rows("SELECT payload FROM \(table) ORDER BY \(order)") }
        let width = RoutingTuning.workers
        guard width > 1, try othersReadWhatThisReads(),
              let before = try scalar("PRAGMA data_version") else { return try plain() }
        // Slices of equal rowid spans, found from the ends of the table's b-tree without walking it.
        var first: Int64 = 0, last: Int64 = 0
        do {
            try forEachTextRow("SELECT min(rowid), max(rowid) FROM \(table)") { row in
                first = row[0].flatMap(Int64.init) ?? 0; last = row[1].flatMap(Int64.init) ?? 0
            }
        } catch { return try plain() }
        let span = last.subtractingReportingOverflow(first)
        guard !span.overflow, span.partialValue >= 4096 else { return try plain() }
        let parts = Int(min(Int64(width), span.partialValue / 2048))
        let ends: [Int64] = (1..<parts).map { first + span.partialValue / Int64(parts) * Int64($0) }
        enum Part { case order(Int64), slice(Int64?, Int64?) }
        enum Read { case order([Int64]), rows([(Int64, Data)]) }
        let work: [Part] = [.order(0)] + (0...ends.count).map { (part: Int) -> Part in
            .slice(part > 0 ? ends[part - 1] : nil, part < ends.count ? ends[part] : nil)
        }
        let url = fileURL
        let read: [Read]
        do {
            read = try ParallelWork.orderedMap(work, width: work.count, observesTask: false) { part -> Read in
                switch part {
                case .order:
                    return .order(try int64s("SELECT rowid FROM \(table) ORDER BY \(order)"))
                case .slice(let after, let upTo):
                    let range = (after.map { " AND rowid > \($0)" } ?? "") + (upTo.map { " AND rowid <= \($0)" } ?? "")
                    return .rows(try Self.readOnlyRows(at: url, "SELECT rowid, payload FROM \(table) WHERE 1\(range)", []) { prepared in
                        guard let blob = sqlite3_column_blob(prepared, 1) else { throw LibraryError.database("Missing record data") }
                        return (sqlite3_column_int64(prepared, 0), Data(bytes: blob, count: Int(sqlite3_column_bytes(prepared, 1))))
                    })
                }
            }
        } catch { return try plain() }
        guard try scalar("PRAGMA data_version") == before, case .order(let ordered) = read.first else { return try plain() }
        var payloads: [Int64: Data] = [:]
        payloads.reserveCapacity(ordered.count)
        for case .rows(let rows) in read.dropFirst() { for (rowid, payload) in rows { payloads[rowid] = payload } }
        guard payloads.count == ordered.count else { return try plain() }
        var result: [Data] = []
        result.reserveCapacity(ordered.count)
        for rowid in ordered {
            guard let payload = payloads[rowid] else { return try plain() }
            result.append(payload)
        }
        return result
    }

    /// The first column of every row of `sql` as an integer.
    private func int64s(_ sql: String) throws -> [Int64] {
        let prepared = try statement(sql, [])
        defer { sqlite3_finalize(prepared) }
        var result: [Int64] = []
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW: result.append(sqlite3_column_int64(prepared, 0))
            case SQLITE_DONE: return result
            default: throw failure()
            }
        }
    }

    /// The main database's journal mode. Asked outside `statement`: SQLite counts this pragma as one
    /// that may write, and asking it changes nothing a read returns (`writeEpoch`).
    private func journalMode() -> String? {
        var prepared: OpaquePointer?
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_prepare_v2(handle, "PRAGMA main.journal_mode", -1, &prepared, nil) == SQLITE_OK,
              sqlite3_step(prepared) == SQLITE_ROW, let text = sqlite3_column_text(prepared, 0) else { return nil }
        return String(cString: text).lowercased()
    }

    /// The first column of every row of `sql`, read on a connection of its own opened read-only.
    private static func readOnlyRows(at url: URL, _ sql: String, _ values: [Value]) throws -> [Data] {
        try readOnlyRows(at: url, sql, values) { prepared in
            guard let blob = sqlite3_column_blob(prepared, 0) else { throw LibraryError.database("Missing record data") }
            return Data(bytes: blob, count: Int(sqlite3_column_bytes(prepared, 0)))
        }
    }

    /// `row` of every row of `sql`, read on a connection of its own opened read-only.
    private static func readOnlyRows<Row>(at url: URL, _ sql: String, _ values: [Value], _ row: (OpaquePointer) throws -> Row) throws -> [Row] {
        var file: OpaquePointer?
        let openKey = opening(url)
        defer { sqlite3_close(file); closed(openKey) }
        func failure() -> LibraryError { .database(file.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open database") }
        guard sqlite3_open_v2(url.path, &file, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { throw failure() }
        #if !canImport(Darwin)
        ClusteredReads.attach(to: file, schema: "main", path: url.path)
        #endif
        // A slice that cannot be read at once is read with the rest on the library's own connection.
        sqlite3_busy_timeout(file, 0)
        var prepared: OpaquePointer?
        defer { sqlite3_finalize(prepared) }
        guard sqlite3_prepare_v2(file, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else { throw failure() }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let result: Int32
            switch value {
            case .text(let string): result = sqlite3_bind_text(prepared, Int32(index + 1), string, -1, transient)
            case .real(let value): result = sqlite3_bind_double(prepared, Int32(index + 1), value)
            case .data(let data): result = data.withUnsafeBytes { sqlite3_bind_blob(prepared, Int32(index + 1), $0.baseAddress, Int32(data.count), transient) }
            }
            guard result == SQLITE_OK else { throw failure() }
        }
        var result: [Row] = []
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW: result.append(try row(prepared))
            case SQLITE_DONE: return result
            default: throw failure()
            }
        }
    }

    /// Every column of each row as text (nil for NULL).
    func forEachTextRow(_ sql: String, _ values: [Value] = [], _ body: ([String?]) throws -> Void) throws {
        let prepared = try statement(sql, values)
        defer { sqlite3_finalize(prepared) }
        let count = sqlite3_column_count(prepared)
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW:
                try body((0..<count).map { column in sqlite3_column_text(prepared, column).map { String(cString: $0) } })
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    /// Track points by the record they came from: what a removed record's track points are looked up by.
    static let trackSourceIndex = "CREATE INDEX IF NOT EXISTS track_source ON track_points(source_id)"

    private func createTemporalSchema() throws {
        try execute("CREATE TABLE entities (id TEXT PRIMARY KEY, kind TEXT NOT NULL, payload BLOB NOT NULL)")
        try execute("CREATE INDEX entities_kind ON entities(kind)")
        try execute("CREATE TABLE evidence_raw (source_id TEXT PRIMARY KEY REFERENCES entities(id), sha256 TEXT UNIQUE NOT NULL, bytes BLOB NOT NULL)")
        try execute("CREATE TABLE track_points (id TEXT PRIMARY KEY, source_id TEXT NOT NULL REFERENCES entities(id), time REAL NOT NULL, payload BLOB NOT NULL)")
        try execute("CREATE INDEX track_time ON track_points(time)")
        try execute(Self.trackSourceIndex)
        try createHistoryIndexes()
        try execute(Self.roadProposalTripIndex)
    }

    /// Streams the first two columns (text, blob) of each row instead of holding every row at once.
    func forEachRow(_ sql: String, _ values: [Value] = [], _ body: (String, Data) throws -> Void) throws {
        let prepared = try statement(sql, values)
        defer { sqlite3_finalize(prepared) }
        while true {
            switch sqlite3_step(prepared) {
            case SQLITE_ROW:
                let id = sqlite3_column_text(prepared, 0).map { String(cString: $0) } ?? ""
                let count = Int(sqlite3_column_bytes(prepared, 1))
                let data = sqlite3_column_blob(prepared, 1).map { Data(bytes: $0, count: count) } ?? Data()
                try body(id, data)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    // MARK: History indexes

    /// Lets the newest trip revision and analysis be found without reading every older one.
    /// Additive only: each indexes what the record already says, SQLite keeps it for any version
    /// of the app that writes a row, and older versions open the library as before.
    func createHistoryIndexes() throws {
        try execute("CREATE INDEX IF NOT EXISTS entities_trip_revision_trip ON entities(\(Self.tripOfRevision)) WHERE kind='tripRevision'")
        try execute("CREATE INDEX IF NOT EXISTS entities_trip_analysis_revision ON entities(\(Self.revisionOfAnalysis)) WHERE kind='tripAnalysis'")
    }
    var hasHistoryIndexes: Bool {
        (try? scalar("SELECT count(*) FROM main.sqlite_schema WHERE type='index' AND name IN ('entities_trip_revision_trip','entities_trip_analysis_revision')")) == "2"
    }
    /// Without statistics SQLite prefers the index on kind and would read every record of the kind;
    /// this names the history index when the library has it, and nothing (the same answer, slower) when not.
    func indexedBy(_ name: String) -> String {
        (try? scalar("SELECT count(*) FROM main.sqlite_schema WHERE type='index' AND name=?", [.text(name)])) == "1" ? " INDEXED BY \(name)" : ""
    }
    /// The same text in the index and in each query, so that SQLite can use the index.
    static let tripOfRevision = "(CASE WHEN json_valid(CAST(payload AS TEXT)) THEN json_extract(CAST(payload AS TEXT),'$.trip.id') END)"
    static let revisionOfAnalysis = "(CASE WHEN json_valid(CAST(payload AS TEXT)) THEN json_extract(CAST(payload AS TEXT),'$.tripRevisionID') END)"

    /// Lets a trip's road proposals of one analysis be read without looking inside every proposal of the
    /// library (gigabytes of them, every trip's and every earlier calculation's). Additive only, as the
    /// history indexes are; a library without it is read the same way, by looking inside every proposal.
    static let roadProposalTripIndex = "CREATE INDEX IF NOT EXISTS entities_road_proposal_trip ON entities(\(tripOfProposal), \(analysisOfProposal)) WHERE kind='roadProposal'"
    static let tripOfProposal = "(CASE WHEN json_valid(CAST(payload AS TEXT)) THEN json_extract(CAST(payload AS TEXT),'$.tripID') END)"
    static let analysisOfProposal = "(CASE WHEN json_valid(CAST(payload AS TEXT)) THEN json_extract(CAST(payload AS TEXT),'$.analysisID') END)"
    var hasRoadProposalTripIndex: Bool {
        (try? scalar("SELECT count(*) FROM main.sqlite_schema WHERE type='index' AND name='entities_road_proposal_trip'")) == "1"
    }

    /// Holds the road areas' records together. They were saved one by one between their maps' bytes, so a big library on a slow
    /// drive took a trip to the drive for each of thousands when a trip opened. Additive only, as the history indexes are; a
    /// library without it is read the same way, from the records themselves.
    static let networkDatasetIndex = "CREATE INDEX IF NOT EXISTS entities_network_dataset ON entities(kind, payload) WHERE kind='networkDataset'"
    var hasNetworkDatasetIndex: Bool {
        (try? scalar("SELECT count(*) FROM main.sqlite_schema WHERE type='index' AND name='entities_network_dataset'")) == "1"
    }
    /// The rows of the road areas' records.
    func networkDatasetRowIDs() throws -> [Int64] { try int64s("SELECT rowid FROM entities WHERE kind='networkDataset' ORDER BY rowid") }
    /// Reads those rows on a connection of its own, so that the system holds their pages.
    static func readAheadRecords(at url: URL, rowIDs: ArraySlice<Int64>) throws {
        let list = rowIDs.map(String.init).joined(separator: ",")
        _ = try readOnlyRows(at: url, "SELECT payload FROM entities WHERE rowid IN (\(list))", [])
    }

    // MARK: Road cache

    /// Attaches the road cache when it is a Trailback road cache; any other file is left alone.
    @discardableResult private func attachRoadCache() -> Bool {
        guard let roadCacheURL, !hasRoadCache else { return hasRoadCache }
        do {
            try execute("ATTACH DATABASE ? AS cache", [.text(roadCacheURL.path)])
            #if !canImport(Darwin)
            ClusteredReads.attach(to: handle, schema: "cache", path: roadCacheURL.path)
            #endif
            guard try scalar("PRAGMA cache.application_id") == String(Self.roadCacheApplicationID),
                  try scalar("SELECT count(*) FROM cache.sqlite_schema WHERE type='table' AND name='network_bytes'") == "1" else {
                try? execute("DETACH DATABASE cache")
                throw LibraryError.database("not a Trailback road cache")
            }
            hasRoadCache = true
        } catch {
            try? execute("DETACH DATABASE cache")
            Logger(subsystem: AppIdentity.logSubsystem, category: "library")
                .error("Road cache not used: \(String(describing: error), privacy: .public)")
        }
        return hasRoadCache
    }

    /// Makes the road cache file when there is none yet, and attaches it. Only outside a transaction.
    /// A file that can never be a road cache (empty, not a database, another database, or one left
    /// half made) is renamed aside, never deleted, and a fresh one takes its place. A file that could
    /// not be read for another reason (busy, no permission) is left alone and nothing is cached.
    @discardableResult func prepareRoadCache() -> Bool {
        guard !hasRoadCache, let roadCacheURL, !isInTransaction else { return hasRoadCache }
        // A road cache is made or set aside outside any statement: never beside a library its check
        // behind opening has not found intact.
        guard (try? confirmIntact()) != nil else { return false }
        let files = FileManager.default
        if files.fileExists(atPath: roadCacheURL.path) {
            if attachRoadCache() { return true }
            guard Self.roadCacheIsUnusable(at: roadCacheURL) == true, Self.setAsideRoadCache(roadCacheURL) else { return false }
        }
        guard Self.createRoadCache(at: roadCacheURL) else { return false }
        return attachRoadCache()
    }

    /// True when the file can never be used as a road cache; nil when it could not be read to tell.
    static func roadCacheIsUnusable(at url: URL) -> Bool? {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
        if size == 0 { return true }
        var file: OpaquePointer?
        let openKey = Self.opening(url)
        defer { sqlite3_close(file); Self.closed(openKey) }
        guard sqlite3_open_v2(url.path, &file, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        func value(_ sql: String) -> (code: Int32, text: String?) {
            var prepared: OpaquePointer?
            defer { sqlite3_finalize(prepared) }
            guard sqlite3_prepare_v2(file, sql, -1, &prepared, nil) == SQLITE_OK else { return (sqlite3_errcode(file) & 0xff, nil) }
            let step = sqlite3_step(prepared)
            guard step == SQLITE_ROW else { return (step & 0xff, nil) }
            return (SQLITE_ROW, sqlite3_column_text(prepared, 0).map { String(cString: $0) })
        }
        let id = value("PRAGMA application_id")
        if id.code == SQLITE_NOTADB { return true }
        guard id.code == SQLITE_ROW else { return nil }
        if id.text != String(roadCacheApplicationID) { return true }
        let table = value("SELECT count(*) FROM sqlite_schema WHERE type='table' AND name='network_bytes'")
        guard table.code == SQLITE_ROW else { return table.code == SQLITE_NOTADB ? true : nil }
        return table.text != "1"
    }

    /// Renames an unusable road cache (and its rollback journal, which belongs to it) to
    /// "RoadCache-unusable-<time>.sqlite" beside it.
    private static func setAsideRoadCache(_ url: URL) -> Bool {
        let folder = url.deletingLastPathComponent(), files = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX"); formatter.timeZone = .gmt; formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        for attempt in 0..<10 {
            let aside = folder.appendingPathComponent("RoadCache-unusable-\(stamp)\(attempt == 0 ? "" : "-\(attempt)").sqlite")
            guard !files.fileExists(atPath: aside.path), !files.fileExists(atPath: aside.path + "-journal") else { continue }
            do {
                try files.moveItem(at: url, to: aside)
                let journal = URL(fileURLWithPath: url.path + "-journal")
                if files.fileExists(atPath: journal.path) { try files.moveItem(at: journal, to: URL(fileURLWithPath: aside.path + "-journal")) }
                Logger(subsystem: AppIdentity.logSubsystem, category: "library").error("Unusable road cache set aside as \(aside.lastPathComponent, privacy: .public)")
                return true
            } catch {
                Logger(subsystem: AppIdentity.logSubsystem, category: "library").error("Road cache not set aside: \(String(describing: error), privacy: .public)")
                return false
            }
        }
        return false
    }

    /// Makes an empty road cache under a temporary name, its mark and table in one transaction, and
    /// only then gives it its name: a stop on the way never leaves a half-made cache in its place.
    private static func createRoadCache(at url: URL) -> Bool {
        let files = FileManager.default
        let partial = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).partial")
        try? files.removeItem(at: partial)
        try? files.removeItem(at: URL(fileURLWithPath: partial.path + "-journal"))
        var file: OpaquePointer?
        let schema = "BEGIN IMMEDIATE; PRAGMA application_id=\(roadCacheApplicationID); "
            + "CREATE TABLE network_bytes (source_id TEXT PRIMARY KEY, sha256 TEXT NOT NULL, bytes BLOB NOT NULL); COMMIT"
        let made = sqlite3_open_v2(partial.path, &file, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
            && sqlite3_exec(file, schema, nil, nil, nil) == SQLITE_OK
        let closed = sqlite3_close(file) == SQLITE_OK
        do {
            guard made, closed else { throw LibraryError.database("road cache not made") }
            try files.moveItem(at: partial, to: url)
            return true
        } catch {
            try? files.removeItem(at: partial)
            Logger(subsystem: AppIdentity.logSubsystem, category: "library").error("Road cache not made: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    // MARK: Packed road areas

    /// The road cache's table of packed areas (`RoadAreaPacking`), made by a fetch or `packRoadCache`. A
    /// version that does not know it reads the areas it holds as not kept, as if the road cache had
    /// lost them, and 동선 계산 fetches them again.
    static let packedRoadTableSchema = "CREATE TABLE IF NOT EXISTS cache.network_packed (source_id TEXT PRIMARY KEY, sha256 TEXT NOT NULL, codec INTEGER NOT NULL, raw_size INTEGER NOT NULL, bytes BLOB NOT NULL)"
    /// Whether the road cache holds packed areas' table. Asked every time, never kept: the explicit
    /// action may make it while the library is open. A road cache that cannot be read has none.
    var hasPackedRoads: Bool {
        guard hasRoadCache else { return false }
        return (try? scalar("SELECT count(*) FROM cache.sqlite_schema WHERE type='table' AND name='network_packed'")) == "1"
    }
    private static let packedRowSQL = "SELECT codec, raw_size, bytes FROM network_packed WHERE source_id=?"
    /// A packed row's raw bytes; nil when it does not unpack to its length.
    private static func unpackedRow(_ prepared: OpaquePointer) -> Data? {
        let codec = Int(sqlite3_column_int64(prepared, 0)), size = sqlite3_column_int64(prepared, 1)
        guard size > 0, size <= Int64(RoadAreaPacking.largestRawSize), let blob = sqlite3_column_blob(prepared, 2) else { return nil }
        return RoadAreaPacking.unpack(codec: codec, rawSize: Int(size), Data(bytes: blob, count: Int(sqlite3_column_bytes(prepared, 2))))
    }
    /// The raw bytes of a packed area in the attached road cache; nil when it holds none or they do not unpack.
    private func packedNetworkBytes(sourceID: String) throws -> Data? {
        guard hasPackedRoads else { return nil }
        let prepared = try statement("SELECT codec, raw_size, bytes FROM cache.network_packed WHERE source_id=?", [.text(sourceID)])
        defer { sqlite3_finalize(prepared) }
        switch sqlite3_step(prepared) {
        case SQLITE_ROW: return Self.unpackedRow(prepared)
        case SQLITE_DONE: return nil
        default: throw failure()
        }
    }
    /// A packed area read on a read-only connection of its own; nil when the cache holds none, they do
    /// not unpack, or the cache has no packed areas at all.
    private static func readOnlyPackedBytes(at cache: URL, _ id: String) throws -> Data? {
        try readOnlyRows(at: cache, packedRowSQL, [.text(id)]) { unpackedRow($0) }.first ?? nil
    }
    /// The road cache's own raw bytes of an area: the plain form first, then the packed one.
    func cachedNetworkBytes(sourceID: String) throws -> Data? {
        guard hasRoadCache else { return nil }
        if let data = try rows("SELECT bytes FROM cache.network_bytes WHERE source_id=?", [.text(sourceID)]).first { return data }
        return try packedNetworkBytes(sourceID: sourceID)
    }

    /// The retained bytes of a road dataset, from the library or from the road cache, in either form.
    func networkBytes(sourceID: UUID) throws -> Data? {
        if let data = try rows("SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(sourceID.uuidString)]).first { return data }
        return try cachedNetworkBytes(sourceID: sourceID.uuidString)
    }
    /// `networkBytes(sourceID:)` of each id, in the order given, a read that fails giving nil as
    /// `try?` would. Read by read-only connections of their own side by side (the library file, then
    /// the road cache), while connections opened now read what this one reads; read in turn on this
    /// connection, as before, for one id, when a read cannot be made at once, or when the library or
    /// the road cache changed while they were read.
    func networkBytes(sourceIDs ids: [UUID]) -> [Data?] {
        func plain() -> [Data?] { ids.map { (try? networkBytes(sourceID: $0)) ?? nil } }
        guard ids.count > 1, RoutingTuning.workers > 1, (try? othersReadWhatThisReads()) == true,
              let before = try? cacheStamp(ignoringReadings: true) else { return plain() }
        let library = fileURL, cache = hasRoadCache ? roadCacheURL : nil, packed = hasPackedRoads
        guard let read = try? ParallelWork.orderedMap(ids, observesTask: false, { id -> Data? in
            if let data = try Self.readOnlyRows(at: library, "SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(id.uuidString)]).first {
                return data
            }
            guard let cache else { return nil }
            if let data = try Self.readOnlyRows(at: cache, "SELECT bytes FROM network_bytes WHERE source_id=?", [.text(id.uuidString)]).first {
                return data
            }
            return packed ? try Self.readOnlyPackedBytes(at: cache, id.uuidString) : nil
        }), (try? cacheStamp(ignoringReadings: true)) == before else { return plain() }
        return read
    }
    /// Reads a dataset's retained bytes as `networkBytes(sourceID:)` does, on a read-only connection of
    /// its own (the library file, then the road cache), from any thread; nil when they are missing or
    /// cannot be read at once.
    var networkBytesReader: @Sendable (UUID) -> Data? {
        let library = fileURL, cache = hasRoadCache ? roadCacheURL : nil
        return { id in
            if let data = try? Self.readOnlyRows(at: library, "SELECT bytes FROM evidence_raw WHERE source_id=?", [.text(id.uuidString)]).first {
                return data
            }
            guard let cache else { return nil }
            if let data = (try? Self.readOnlyRows(at: cache, "SELECT bytes FROM network_bytes WHERE source_id=?", [.text(id.uuidString)]))?.first {
                return data
            }
            // A cache without packed areas fails this read as having none.
            return (try? Self.readOnlyPackedBytes(at: cache, id.uuidString)) ?? nil
        }
    }
    func networkByteCount(sourceID: UUID) throws -> Int64 {
        let cached = (hasRoadCache ? " UNION ALL SELECT length(bytes) FROM cache.network_bytes WHERE source_id=?1" : "")
            + (hasPackedRoads ? " UNION ALL SELECT raw_size FROM cache.network_packed WHERE source_id=?1" : "")
        let value = try scalar("SELECT coalesce((SELECT length(bytes) FROM evidence_raw WHERE source_id=?1\(cached) LIMIT 1),0)",
            [.text(sourceID.uuidString)])
        return value.flatMap { Int64($0) } ?? 0
    }
    /// The records whose bytes the library itself holds.
    func libraryNetworkIDs() throws -> Set<String> {
        var ids = Set<String>()
        try forEachRow("SELECT source_id, x'' FROM evidence_raw") { id, _ in ids.insert(id) }
        return ids
    }
    /// The datasets whose bytes the road cache holds; empty when the cache cannot be read.
    func cachedNetworkIDs() -> Set<String> {
        guard hasRoadCache else { return [] }
        var ids = Set<String>()
        do {
            try forEachRow("SELECT source_id, x'' FROM cache.network_bytes") { id, _ in ids.insert(id) }
            if hasPackedRoads { try forEachRow("SELECT source_id, x'' FROM cache.network_packed") { id, _ in ids.insert(id) } }
        }
        catch {
            Logger(subsystem: AppIdentity.logSubsystem, category: "library").error("Road cache unreadable: \(String(describing: error), privacy: .public)")
            return []
        }
        return ids
    }
    func deleteNetworkBytes(sourceID: UUID) throws {
        try execute("DELETE FROM evidence_raw WHERE source_id=?", [.text(sourceID.uuidString)])
        if hasRoadCache { try execute("DELETE FROM cache.network_bytes WHERE source_id=?", [.text(sourceID.uuidString)]) }
        if hasPackedRoads { try execute("DELETE FROM cache.network_packed WHERE source_id=?", [.text(sourceID.uuidString)]) }
    }
    /// The same for every area whose id is a row of `table` (a table with one column, `id`).
    func deleteNetworkBytes(listedIn table: String) throws {
        try execute("DELETE FROM evidence_raw WHERE source_id IN (SELECT id FROM \(table))")
        if hasRoadCache { try execute("DELETE FROM cache.network_bytes WHERE source_id IN (SELECT id FROM \(table))") }
        if hasPackedRoads { try execute("DELETE FROM cache.network_packed WHERE source_id IN (SELECT id FROM \(table))") }
    }
    /// A copy of the road cache for a backup of the whole library; nothing when there is no cache.
    func backupRoadCache(to destination: URL) throws {
        guard hasRoadCache else { return }
        try execute("VACUUM cache INTO ?", [.text(destination.path)])
    }

    func sources() throws -> [SourceRecord] {
        decodeReadable(try rows("SELECT payload FROM sources ORDER BY path"), as: SourceRecord.self, kind: "sources")
    }
    /// A folder or photo whose record cannot be read is not there, as in the full lists.
    func source(id: UUID) throws -> SourceRecord? {
        try rows("SELECT payload FROM sources WHERE id=? LIMIT 1", [.text(id.uuidString)])
            .first.flatMap { try? JSONDecoder().decode(SourceRecord.self, from: $0) }
    }
    func photos() throws -> [PhotoRecord] {
        try kept("photos", as: PhotoRecord.self, kind: "photos") {
            decodeReadable(try orderedPayloadsSideBySide(table: "photos", order: "path, rowid"), as: PhotoRecord.self, kind: "photos")
        }
    }
    func photo(id: UUID) throws -> PhotoRecord? {
        try rows("SELECT payload FROM photos WHERE id=?", [.text(id.uuidString)])
            .first.flatMap { try? JSONDecoder().decode(PhotoRecord.self, from: $0) }
    }
    func photo(sourceID: UUID, relativePath: String) throws -> PhotoRecord? {
        try rows("SELECT payload FROM photos WHERE source_id=? AND path=? LIMIT 1", [.text(sourceID.uuidString), .text(relativePath)])
            .first.flatMap { try? JSONDecoder().decode(PhotoRecord.self, from: $0) }
    }
    /// The ids of a folder's photos from the rows' keys, also for a record whose payload cannot be read.
    func photoIDs(sourceID: UUID) throws -> Set<UUID> {
        Set(try rows("SELECT CAST(id AS BLOB) FROM photos WHERE source_id=?", [.text(sourceID.uuidString)])
            .compactMap { String(data: $0, encoding: .utf8).flatMap(UUID.init(uuidString:)) })
    }
    func save(_ source: SourceRecord) throws {
        try execute("INSERT INTO sources(id,path,payload) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET path=excluded.path,payload=excluded.payload", [.text(source.id.uuidString), .text(source.originalPath), .data(try JSONEncoder().encode(source))])
    }
    func save(_ photo: PhotoRecord) throws {
        try execute("INSERT INTO photos(id,source_id,path,payload) VALUES(?,?,?,?) ON CONFLICT(id) DO UPDATE SET payload=excluded.payload", [.text(photo.id.uuidString), .text(photo.sourceID.uuidString), .text(photo.relativePath), .data(try JSONEncoder().encode(photo))])
    }
    func backup(to destination: URL) throws {
        try execute("VACUUM INTO ?", [.text(destination.path)])
    }
    /// A copy of the main database as it is now, for the automatic copies: the file is cloned while a
    /// read holds every writer off, so the copy is the committed database page for page, made at once
    /// on APFS instead of rewritten page by page on one thread. Any other journal mode, or a clone that
    /// fails, copies as `backup` does.
    func snapshot(to destination: URL) throws {
        // The clone is written outside any statement, so it waits here for the check behind opening.
        try confirmIntact()
        guard !isInTransaction, journalMode() == "delete" else { return try backup(to: destination) }
        // The read lock: from the first read until COMMIT no connection can write the file, and a
        // journal left by a crash has been rolled back before the read returns.
        try execute("BEGIN")
        do {
            _ = try scalar("SELECT count(*) FROM sqlite_master")
            #if canImport(Darwin)
            let cloned = copyfile(fileURL.path, destination.path, nil, copyfile_flags_t(COPYFILE_CLONE | COPYFILE_DATA)) == 0
            #else
            let cloned = false // no file clone here: the copy is made as `backup` makes it
            #endif
            try execute("COMMIT")
            if !cloned { try? FileManager.default.removeItem(at: destination); try backup(to: destination) }
        } catch {
            if isInTransaction { try? execute("ROLLBACK") }
            throw error
        }
    }
    /// Reopens a migration backup read-only: it must pass SQLite's own check, still be the
    /// version-1 Journey library, and hold as many photos and folders as the library it copies.
    static func backupIsIntact(at url: URL, photos: String?, sources: String?) -> Bool {
        var copy: OpaquePointer?
        let openKey = opening(url)
        defer { sqlite3_close(copy); closed(openKey) }
        guard sqlite3_open_v2(url.path, &copy, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
        func value(_ sql: String) -> String? {
            var prepared: OpaquePointer?
            defer { sqlite3_finalize(prepared) }
            guard sqlite3_prepare_v2(copy, sql, -1, &prepared, nil) == SQLITE_OK, sqlite3_step(prepared) == SQLITE_ROW,
                  let text = sqlite3_column_text(prepared, 0) else { return nil }
            return String(cString: text)
        }
        return value("PRAGMA quick_check") == "ok" && value("PRAGMA application_id") == String(applicationID)
            && value("PRAGMA user_version") == "1" && photos != nil && sources != nil
            && value("SELECT count(*) FROM photos") == photos && value("SELECT count(*) FROM sources") == sources
    }
    private func failure() -> LibraryError {
        let error = LibraryError.database(handle.map { String(cString: sqlite3_errmsg($0)) } ?? "Connection closed")
        LastDatabaseFailure.note(handle.map { "\(sqlite3_extended_errcode($0)), system \(sqlite3_system_errno($0)): \(String(cString: sqlite3_errmsg($0)))" } ?? "connection closed")
        // A read that found the file damaged before the check behind opening answered: what the check
        // says when it did not find the library intact, as opening would have said before any read.
        guard checkBehind != nil, let handle, [SQLITE_NOTADB, SQLITE_CORRUPT].contains(sqlite3_errcode(handle) & 0xff) else { return error }
        do { try confirmIntact() } catch let verdict as LibraryError { return verdict } catch {}
        return error
    }
}


/// SQLite's codes behind the last failed statement, for the log line of a job that failed on it: the owner's text leaves them out.
public enum LastDatabaseFailure {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var text: String?
    static func note(_ line: String) { lock.lock(); text = line; lock.unlock() }
    public static func take() -> String? { lock.lock(); defer { lock.unlock(); text = nil }; return text }
}

/// TRAILBACK_SQL_TRACE=1: one line on standard error for each statement that took over 30 ms or whose run fetched over 1 MB of pages
/// through the session's connection (page-cache misses times the page size, read at the statement's end: other work on the connection
/// in between is counted with it). Says where a trip's reads go.
enum SQLReadTrace {
    private static let on = ProcessInfo.processInfo.environment["TRAILBACK_SQL_TRACE"] == "1"
    nonisolated(unsafe) private static var lastMisses: Int32 = 0
    static func attach(to handle: OpaquePointer?) {
        guard on, let handle else { return }
        sqlite3_trace_v2(handle, UInt32(SQLITE_TRACE_PROFILE), { _, _, statement, elapsed in
            guard let raw = statement, let elapsed else { return 0 }
            let statement = OpaquePointer(raw)
            let nanoseconds = elapsed.assumingMemoryBound(to: Int64.self).pointee
            let db = sqlite3_db_handle(statement)
            var current: Int32 = 0, high: Int32 = 0
            sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_MISS, &current, &high, 0)
            let fetched = Int(current &- SQLReadTrace.lastMisses) * 4096
            SQLReadTrace.lastMisses = current
            let ms = Int(nanoseconds / 1_000_000)
            guard ms >= 30 || fetched >= 1 << 20 else { return 0 }
            let text = sqlite3_sql(statement).map { String(cString: $0) } ?? ""
            let line = text.replacingOccurrences(of: "\n", with: " ").prefix(140)
            FileHandle.standardError.write(Data("sql \(ms) ms, ~\(fetched / 1024) KB fetched: \(line)\n".utf8))
            return 0
        }, nil)
    }
}
