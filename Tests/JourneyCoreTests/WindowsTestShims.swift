import Foundation
#if os(Windows)
import ucrt

// The POSIX calls some tests make, spelled for Windows: no user is root, and usleep sleeps the thread.
func getuid() -> UInt32 { 1000 }
typealias useconds_t = UInt32
func usleep(_ microseconds: UInt32) { Thread.sleep(forTimeInterval: Double(microseconds) / 1_000_000) }
#endif
