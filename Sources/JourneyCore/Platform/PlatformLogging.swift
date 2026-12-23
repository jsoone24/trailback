#if !canImport(os)
import Foundation

// Where Apple's unified logging (`os`) is missing (Windows, Linux), the few `Logger` calls in the core
// write one line to standard error instead. The names and the `privacy:` argument match `os`, so the
// call sites read the same on every platform; on Apple platforms this file is empty and `os` is used.

/// How a value in a log line would be shown by `os`. Off Apple platforms every value is written as is:
/// the log goes only to the process's own standard error, never to a shared system log.
struct OSLogPrivacy: Sendable {
    static let `public` = OSLogPrivacy()
    static let `private` = OSLogPrivacy()
    static let sensitive = OSLogPrivacy()
    static let auto = OSLogPrivacy()
}

struct OSLogMessage: ExpressibleByStringInterpolation, Sendable {
    struct StringInterpolation: StringInterpolationProtocol, Sendable {
        var text = ""
        init(literalCapacity: Int, interpolationCount: Int) { text.reserveCapacity(literalCapacity) }
        mutating func appendLiteral(_ literal: String) { text += literal }
        mutating func appendInterpolation<T>(_ value: T, privacy: OSLogPrivacy = .auto) { text += String(describing: value) }
    }
    let text: String
    init(stringLiteral value: String) { text = value }
    init(stringInterpolation: StringInterpolation) { text = stringInterpolation.text }
}

struct Logger: Sendable {
    let subsystem: String, category: String
    init(subsystem: String, category: String) { self.subsystem = subsystem; self.category = category }

    func debug(_ message: OSLogMessage) { write("debug", message) }
    func info(_ message: OSLogMessage) { write("info", message) }
    func notice(_ message: OSLogMessage) { write("notice", message) }
    func warning(_ message: OSLogMessage) { write("warning", message) }
    func error(_ message: OSLogMessage) { write("error", message) }
    func fault(_ message: OSLogMessage) { write("fault", message) }

    private func write(_ level: String, _ message: OSLogMessage) {
        #if !DEBUG
        guard level != "debug" else { return }
        #endif
        let line = "[\(subsystem):\(category)] \(level): \(message.text)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}

/// `os`'s lock around a value, made from `NSLock` where `os` is missing. Only what the core uses.
final class OSAllocatedUnfairLock<State>: @unchecked Sendable {
    private let lock = NSLock()
    private var state: State
    init(initialState: State) { state = initialState }
    func withLock<R>(_ body: (inout State) throws -> R) rethrows -> R {
        lock.lock(); defer { lock.unlock() }
        return try body(&state)
    }
}
#endif
