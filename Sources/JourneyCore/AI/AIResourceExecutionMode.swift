import Foundation

/// Runtime choice for one request, never a saved policy or permission to transmit data.
/// Callers expose the acknowledged mode only after a direct, explicit user action.
public enum AIResourceExecutionMode: Sendable {
    case automatic
    case userAcknowledgedPressure

    public func shouldCancel(for pressure: AIHostMemoryPressure) -> Bool {
        pressure == .unavailable || (self == .automatic && pressure == .critical)
    }
}
