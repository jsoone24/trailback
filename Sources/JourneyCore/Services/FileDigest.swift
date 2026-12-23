import Foundation
import Crypto

public enum FileDigest {
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    public static func sha256(of url: URL) throws -> String {
        let file = try WindowsFileGuard.readingHandle(url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
    /// Like `sha256(of:)`, asking `stop` where that one looks at the task's cancellation (after each
    /// block of 1 MB is read, before it is hashed) and throwing `CancellationError` once it says so.
    /// For helper threads, which cannot see the task.
    public static func sha256(of url: URL, stop: () -> Bool) throws -> String {
        let file = try WindowsFileGuard.readingHandle(url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1_048_576), !block.isEmpty {
            if stop() { throw CancellationError() }
            hash.update(data: block)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
