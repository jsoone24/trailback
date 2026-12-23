import Foundation
#if canImport(CVolumeID)
import CVolumeID
#endif

/// How a photo's size and time are read quickly where Foundation's own way is slow. A Windows file's time arrives as
/// 100-nanosecond ticks since 1601 and Foundation turns it into a `Date` in a way this code cannot see, while a library
/// keeps these dates and compares them exactly: a different last digit would mark every photo changed. So the
/// conversion is not assumed. Each way of converting is tried against Foundation's own date for the first few files read,
/// and only a way that matches every one of them is used; if none does, the quick read stays off.
enum FastFingerprint {
    /// The ways a tick count has been turned into a `Date`.
    static let conversions: [@Sendable (Int64) -> Date] = [
        { ticks in Date(timeIntervalSince1970: Double(ticks - epochTicks) / 10_000_000) },
        { ticks in
            let seconds = (ticks - epochTicks) / 10_000_000, nanos = ((ticks - epochTicks) % 10_000_000) * 100
            return Date(timeIntervalSince1970: TimeInterval(seconds) + TimeInterval(nanos) / 1_000_000_000)
        },
        { ticks in
            let seconds = (ticks - epochTicks) / 10_000_000, nanos = ((ticks - epochTicks) % 10_000_000) * 100
            return Date(timeIntervalSinceReferenceDate: TimeInterval(seconds - 978_307_200) + TimeInterval(nanos) / 1_000_000_000)
        },
        { ticks in Date(timeIntervalSinceReferenceDate: Double(ticks - epochTicks) / 10_000_000 - 978_307_200) },
        { ticks in Date(timeIntervalSinceReferenceDate: Double(ticks) / 10_000_000 - 12_622_780_800) },
        { ticks in Date(timeIntervalSinceReferenceDate: Double(ticks) * 1e-7 - 12_622_780_800) },
        { ticks in Date(timeIntervalSince1970: Double(ticks) / 10_000_000 - 11_644_473_600) },
        { ticks in Date(timeIntervalSince1970: Double((ticks - epochTicks) / 10_000_000)) },
        { ticks in Date(timeIntervalSinceReferenceDate: Double(((ticks - epochTicks) / 10_000_000) - 978_307_200)) },
        { ticks in Date(timeIntervalSince1970: Double((ticks - epochTicks) / 10) / 1_000_000) },
        { ticks in Date(timeIntervalSince1970: Double((ticks - epochTicks) / 10_000) / 1_000) },
    ]
    /// 1970-01-01 in 100-nanosecond ticks since 1601.
    static let epochTicks: Int64 = 116_444_736_000_000_000

    private static let lock = NSLock()
    nonisolated(unsafe) private static var candidates = Array(conversions.indices)
    nonisolated(unsafe) private static var checked = 0
    nonisolated(unsafe) private static var chosen: Int?
    nonisolated(unsafe) private static var off = false
    nonisolated(unsafe) private static var sawFraction = false

    /// The converter to use for this read: while calibrating, nil (the caller reads the long way and reports back).
    static func calibrated() -> (@Sendable (Int64) -> Date)? {
        lock.lock(); defer { lock.unlock() }
        guard !off, let chosen else { return nil }
        return conversions[chosen]
    }
    /// For the import trace: "off", "conversion N" or "calibrating".
    static var state: String { lock.lock(); defer { lock.unlock() }; return off ? "off" : chosen.map { "conversion \($0)" } ?? "calibrating" }
    static var isOff: Bool { lock.lock(); defer { lock.unlock() }; return off }

    /// One file's ticks and Foundation's date for the same file, read the long way, while the first few are compared.
    static func calibrate(ticks: Int64, foundation: Date) {
        lock.lock(); defer { lock.unlock() }
        guard !off, chosen == nil else { return }
        // TRAILBACK_FASTFP_TRACE=1: the first files' ticks, Foundation's date and every conversion's, to see which differs and how.
        if checked < 4, ProcessInfo.processInfo.environment["TRAILBACK_FASTFP_TRACE"] != nil {
            let values = conversions.enumerated().map { "\($0.offset):\($0.element(ticks).timeIntervalSinceReferenceDate)" }.joined(separator: " ")
            FileHandle.standardError.write(Data("fast fingerprint: ticks \(ticks) foundation \(foundation.timeIntervalSinceReferenceDate) | \(values)\n".utf8))
        }
        candidates = candidates.filter { conversions[$0](ticks) == foundation }
        checked += 1
        if ticks % 10_000_000 != 0 { sawFraction = true }
        // Three files that agree, at least one of them with a fraction of a second (the conversions differ only there); a
        // volume that keeps whole seconds only is decided after fifty.
        if candidates.isEmpty { off = true } else if (checked >= 3 && sawFraction) || checked >= 50 { chosen = candidates.first }
    }

    #if os(Windows) && canImport(CVolumeID)
    /// Size and ticks of a plain file in one call; nil for a folder, a link or placeholder (anything with the reparse bit)
    /// and for anything this cannot read, which the caller reads the long way.
    static func stat(_ url: URL) -> (bytes: Int, ticks: Int64)? {
        var size: Int64 = 0, ticks: Int64 = 0, attributes: UInt32 = 0
        guard cvolumeid_file_stat(WindowsFileGuard.mended(url.path), &size, &ticks, &attributes) == 0 else { return nil }
        // directory 0x10, reparse point 0x400, offline 0x1000, recall on open/data access 0x40000/0x400000
        guard attributes & (0x10 | 0x400 | 0x1000 | 0x40000 | 0x400000) == 0 else { return nil }
        return (Int(size), ticks)
    }
    #endif
}
