import Foundation
#if os(Linux)
import Glibc

/// Work that should give way to the screen. On the Mac a queue's quality of service does that. Dispatch on Linux leaves every
/// thread at the same priority whatever the queue says (the thread's nice value stays 0), so the work runs on threads of its own,
/// nice 10, that end with it: a thread of the shared pool lowered once could not be raised again by a program that is not root.
/// Only Linux uses it; the Mac and Windows keep the plain parallel map.
enum BackgroundWork {
    private final class Box<R: Sendable>: @unchecked Sendable {
        let lock = NSLock()
        var next = 0
        var results: [R?]
        init(_ count: Int) { results = Array(repeating: nil, count: count) }
    }

    static func map<T: Sendable, R: Sendable>(_ items: [T], width: Int, _ transform: @escaping @Sendable (T) -> R) -> [R] {
        guard items.count > 0 else { return [] }
        let box = Box<R>(items.count)
        let done = DispatchGroup()
        for _ in 0..<max(1, min(width, items.count)) {
            done.enter()
            let thread = Thread {
                // Zero is the calling thread: nice values are per thread on Linux.
                _ = setpriority(__priority_which_t(PRIO_PROCESS.rawValue), 0, 10)
                while true {
                    box.lock.lock()
                    let index = box.next
                    box.next += 1
                    box.lock.unlock()
                    guard index < items.count else { break }
                    let value = transform(items[index])
                    box.lock.lock(); box.results[index] = value; box.lock.unlock()
                }
                done.leave()
            }
            thread.start()
        }
        done.wait()
        return box.results.map { $0! }
    }
}
#endif
