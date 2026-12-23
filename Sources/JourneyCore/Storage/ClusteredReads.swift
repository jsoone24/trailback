#if !canImport(Darwin)
import CSQLite
import Dispatch
import Foundation

/// Off the Mac, a big library on a cold drive is read one 4 KB page at a time, and each page is a round trip to the drive.
/// The first time a page is wanted, the 16 KB around it (`blockBytes`: a record and the pages it runs over into) are read first,
/// so that the system holds them. At the third such block in a part of the file, or the first one behind a part read whole, the
/// whole part (`clusterBytes`) is read. Records that lie together so come in few reads, and records scattered one to a part (the
/// road areas between their maps' bytes) do not bring those maps along. A drive whose small reads take milliseconds each (a disk
/// that has to move its head) gives a megabyte in little more time, so there every part is read whole at once. SQLite then reads its page as it always does: what it
/// gets, its locks and its file are its own.
enum ClusteredReads {
    /// TRAILBACK_READ_CLUSTER sets the part's size in KB for measuring; 0 turns it off.
    static let clusterBytes: Int = {
        guard let text = ProcessInfo.processInfo.environment["TRAILBACK_READ_CLUSTER"], let kilobytes = Int(text) else { return 256 << 10 }
        return kilobytes <= 0 ? 0 : (min(max(kilobytes, 16), 4096) / 16 * 16) << 10
    }()
    private static let blockBytes = 16 << 10
    private static let blocksInPart = max(clusterBytes / blockBytes, 1)
    /// What a drive with slow small reads is read by, and how slow that is.
    private static let slowDriveBlocks = max((1 << 20) / blockBytes, blocksInPart)
    private static let slowMilliseconds = 3.0
    /// A main database up to this size is read ahead whole (`Database.readAhead`).
    private static let wholeFileLimit: sqlite3_int64 = 1 << 30

    /// The blocks of one file already read, shared by the connections that have it open.
    private final class Parts: @unchecked Sendable {
        private let lock = NSLock()
        private var read: [UInt64] = []
        /// How many more of the small reads were slow than quick: one long wait (a drive waking up) says nothing about the drive.
        private var slowReads = 0
        private var isSlowDrive = false
        private func has(_ block: Int) -> Bool { block >> 6 < read.count && read[block >> 6] & (1 << UInt64(block & 63)) != 0 }
        private func mark(_ block: Int) {
            if block >> 6 >= read.count { read += [UInt64](repeating: 0, count: block >> 6 + 1 - read.count) }
            read[block >> 6] |= 1 << UInt64(block & 63)
        }
        /// The blocks to read before a page of `block` is, counted as read from then on; nil when it was read before.
        func wanted(for block: Int) -> Range<Int>? {
            lock.lock(); defer { lock.unlock() }
            guard !has(block) else { return nil }
            let count = isSlowDrive ? ClusteredReads.slowDriveBlocks : ClusteredReads.blocksInPart
            let start = block / count * count, part = start..<(start + count)
            if isSlowDrive { part.forEach(mark); return part }
            let followsWhole = start > 0 && ((start - count)..<start).allSatisfy(has)
            guard followsWhole || part.reduce(0, { $0 + (has($1) ? 1 : 0) }) >= 2 else { mark(block); return block..<(block + 1) }
            part.forEach(mark)
            return part
        }
        func smallReadTook(_ milliseconds: Double) {
            lock.lock(); defer { lock.unlock() }
            slowReads = milliseconds > ClusteredReads.slowMilliseconds ? slowReads + 1 : max(slowReads - 1, 0)
            if slowReads >= 16 { isSlowDrive = true }
        }
    }
    private final class WeakParts { weak var parts: Parts?; init(_ parts: Parts) { self.parts = parts } }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: WeakParts] = [:]
    private static func parts(of path: String) -> Parts {
        lock.lock(); defer { lock.unlock() }
        if let parts = known[path]?.parts { return parts }
        let parts = Parts()
        known = known.filter { $0.value.parts != nil }
        known[path] = WeakParts(parts)
        return parts
    }

    /// One open file's methods: SQLite's own with `xRead` and `xClose` replaced. `methods` is first, so the file's `pMethods` leads back here.
    private struct Table {
        var methods: sqlite3_io_methods
        let original: UnsafePointer<sqlite3_io_methods>
        let parts: Unmanaged<Parts>
        let buffer: UnsafeMutableRawPointer
        /// Set only while a slow drive is played for a test.
        let slow: SlowDriveModel?
        func read(_ file: UnsafeMutablePointer<sqlite3_file>, _ target: UnsafeMutableRawPointer?, _ amount: Int32, _ offset: sqlite3_int64) -> Int32 {
            slow?.wait(amount: Int(amount), offset: Int(offset))
            return original.pointee.xRead(file, target, amount, offset)
        }
    }
    private static func table(of file: UnsafeMutablePointer<sqlite3_file>) -> UnsafeMutablePointer<Table> {
        UnsafeMutableRawPointer(mutating: file.pointee.pMethods!).assumingMemoryBound(to: Table.self)
    }

    /// Reads the file of `schema` on this connection in parts from now on. Call it right after the file is opened.
    static func attach(to handle: OpaquePointer?, schema: String, path: String) {
        guard clusterBytes > 0 || SlowDriveModel.isOn, let handle else { return }
        var pointer: UnsafeMutablePointer<sqlite3_file>?
        guard sqlite3_file_control(handle, schema, SQLITE_FCNTL_FILE_POINTER, &pointer) == SQLITE_OK,
              let file = pointer, let original = file.pointee.pMethods, original.pointee.xRead != nil, original.pointee.xClose != nil else { return }
        if schema == "main", !SlowDriveModel.isOn, ProcessInfo.processInfo.environment["TRAILBACK_READ_CLUSTER"] == nil {
            var size: sqlite3_int64 = 0
            guard original.pointee.xFileSize?(file, &size) == SQLITE_OK, size > wholeFileLimit else { return }
        }
        var methods = original.pointee
        methods.xRead = { file, target, amount, offset in
            guard let file else { return SQLITE_IOERR }
            let table = ClusteredReads.table(of: file)
            // The header fields SQLite looks at on every transaction are not pages.
            if amount >= 1024, ClusteredReads.clusterBytes > 0 {
                let parts = table.pointee.parts.takeUnretainedValue()
                if let blocks = parts.wanted(for: Int(offset) / ClusteredReads.blockBytes) {
                    // Only so that the system has these bytes: a short or failed read is left to SQLite's own read below.
                    let start = DispatchTime.now().uptimeNanoseconds
                    _ = table.pointee.read(file, table.pointee.buffer, Int32(blocks.count * ClusteredReads.blockBytes),
                                           sqlite3_int64(blocks.lowerBound * ClusteredReads.blockBytes))
                    if blocks.count == 1 { parts.smallReadTook(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6) }
                }
            }
            return table.pointee.read(file, target, amount, offset)
        }
        methods.xClose = { file in
            guard let file else { return SQLITE_IOERR }
            let table = ClusteredReads.table(of: file), original = table.pointee.original
            file.pointee.pMethods = original
            table.pointee.parts.release()
            table.pointee.buffer.deallocate()
            table.deinitialize(count: 1)
            table.deallocate()
            return original.pointee.xClose(file)
        }
        let table = UnsafeMutablePointer<Table>.allocate(capacity: 1)
        table.initialize(to: Table(methods: methods, original: original, parts: Unmanaged.passRetained(parts(of: path)),
                                   buffer: .allocate(byteCount: slowDriveBlocks * blockBytes, alignment: 4096), slow: SlowDriveModel.of(path)))
        file.pointee.pMethods = UnsafeRawPointer(table).assumingMemoryBound(to: sqlite3_io_methods.self)
    }
}
#endif
