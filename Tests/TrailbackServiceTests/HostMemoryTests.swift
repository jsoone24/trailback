#if os(Linux)
import Foundation
import Testing
import JourneyCore

/// The memory the local AI is admitted by, read from /proc on Linux (it was "unavailable" there, which refused every run).
struct HostMemoryTests {
    private let meminfo = "MemTotal:       16000000 kB\nMemFree:         500000 kB\nMemAvailable:   8000000 kB\n"

    @Test func availableMemoryAndStallDecidePressure() {
        let calm = AIHostResources.linuxSnapshot(meminfo: meminfo, pressureFile: "some avg10=0.50 avg60=0.10 avg300=0.00 total=1\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n")
        #expect(calm.pressure == .normal)
        #expect(calm.reclaimableBytes == 8_000_000 * 1024)
        #expect(AIHostResources.linuxSnapshot(meminfo: meminfo, pressureFile: "some avg10=12.00 avg60=1 avg300=0 total=1\n").pressure == .warning)
        #expect(AIHostResources.linuxSnapshot(meminfo: meminfo, pressureFile: "some avg10=55.00 avg60=1 avg300=0 total=1\n").pressure == .critical)
    }

    @Test func withoutPressureFileTheShareLeftDecides() {
        #expect(AIHostResources.linuxSnapshot(meminfo: meminfo, pressureFile: nil).pressure != .unavailable)
        #expect(AIHostResources.linuxSnapshot(meminfo: nil, pressureFile: nil).pressure == .unavailable)
    }
}
#endif
