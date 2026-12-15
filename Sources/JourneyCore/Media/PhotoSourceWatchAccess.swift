#if os(macOS)
import Foundation

/// Retain alongside the watch/worker to balance this Mac's own read-only bookmark lease.
public final class PhotoSourceWatchAccess {
    private let scope: ScopedAccess
    public var url: URL { scope.url }
    /// Recheck the originally approved identity at each read boundary, not only at stream startup.
    public let validation: PhotoArrivalAccessValidation
    init(_ scope: ScopedAccess, validate: @escaping @Sendable () throws -> Void) {
        self.scope = scope; self.validation = PhotoArrivalAccessValidation(validate)
    }
}
#endif
