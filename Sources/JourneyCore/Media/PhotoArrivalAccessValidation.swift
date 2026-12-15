import Foundation

/// Immutable identity check from this Mac's approved root, safe to pass into an actor's read operation.
public struct PhotoArrivalAccessValidation: Sendable {
    private let check: @Sendable () throws -> Void
    init(_ check: @escaping @Sendable () throws -> Void) { self.check = check }
    func validate() throws { try check() }
}
