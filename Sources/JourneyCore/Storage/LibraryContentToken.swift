import Foundation

/// `FirstScreen.token` in the library folder: one UUID line that stands for "nothing that a screen shows has been written since it was made".
/// The file is removed before the first statement that changes anything but the machine readings of photos (`Database.readingKinds`), by any
/// call of this process (a crash after the write began finds it gone, never stale); `value()` makes a new one when there is none. A client
/// that keeps a drawn screen with the value it read can show that screen again while the value is the same.
public final class LibraryContentToken: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var mayExist = true
    init(folder: URL) { url = folder.appendingPathComponent("FirstScreen.token") }

    /// Removes the file if there is one; a call costs a lock and a flag once the file is gone.
    func contentWillChange() {
        lock.lock(); defer { lock.unlock() }
        guard mayExist else { return }
        try? FileManager.default.removeItem(at: url)
        mayExist = false
    }

    /// The mark's value: the file's, or a new UUID written now.
    public func value() throws -> String {
        lock.lock(); defer { lock.unlock() }
        if mayExist, let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if UUID(uuidString: trimmed) != nil { return trimmed }
        }
        let fresh = UUID().uuidString
        try ReplaceableFile.write(Data((fresh + "\n").utf8), to: url)
        mayExist = true
        return fresh
    }
}
