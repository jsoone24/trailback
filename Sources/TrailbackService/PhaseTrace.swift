import Foundation

/// Times the steps of one call and prints them on standard error when TRAILBACK_RPC_TRACE=1 (otherwise it does nothing).
struct PhaseTrace {
    private static let on = ProcessInfo.processInfo.environment["TRAILBACK_RPC_TRACE"] == "1"
    private let label: String
    private var at = DispatchTime.now().uptimeNanoseconds
    init(_ label: String) { self.label = label }
    mutating func step(_ name: String) {
        guard Self.on else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardError.write(Data("\(label) \(name) \(Int((Double(now - at) / 1e6).rounded())) ms\n".utf8))
        at = now
    }
}

/// A trace the steps of which are reported from inside another module's closure.
final class TraceBox: @unchecked Sendable {
    private var trace: PhaseTrace
    init(_ trace: PhaseTrace) { self.trace = trace }
    func step(_ name: String) { trace.step(name) }
}
