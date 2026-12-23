import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(ucrt)
import ucrt
#endif
#if os(Windows)
import WinSDK
#endif

public enum AIHostMemoryPressure: String, Codable, Sendable { case normal, warning, critical, unavailable }
public enum AIResourceWorkload: Sendable { case nativeOCR, languageModel(fileBytes: UInt64) }
public struct AIHostResourceSnapshot: Codable, Sendable {
    public let pressure: AIHostMemoryPressure
    public let reclaimableBytes: UInt64?
    public let physicalBytes: UInt64
    public let sampledUptime: Double
    /// Conservative admission heuristic, not a process memory limit or a promise about peak model allocation.
    public func admissionFailure(for workload: AIResourceWorkload, nowUptime: Double = ProcessInfo.processInfo.systemUptime,
                                 executionMode: AIResourceExecutionMode = .automatic) -> String? {
        guard sampledUptime.isFinite, nowUptime.isFinite, sampledUptime >= 0, nowUptime >= sampledUptime, nowUptime - sampledUptime <= 5 else { return String(localized: "메모리 관측값이 오래되었거나 유효하지 않습니다. 실행 전에 다시 확인하세요.") }
        let acknowledgesPressure: Bool
        if case .languageModel = workload { acknowledgesPressure = executionMode == .userAcknowledgedPressure }
        else { acknowledgesPressure = false }
        guard pressure != .unavailable, acknowledgesPressure || pressure != .critical else { return String(localized: "메모리 압력이 높거나 상태를 확인할 수 없습니다.") }
        guard let reclaimableBytes, physicalBytes > 0, reclaimableBytes <= physicalBytes else { return String(localized: "메모리 여유를 확인할 수 없습니다.") }
        let needed: UInt64
        switch workload {
        case .nativeOCR: needed = 256 * 1024 * 1024
        case .languageModel(let bytes):
            guard acknowledgesPressure || pressure == .normal else { return String(localized: "모델을 불러오려면 메모리 압력이 정상이어야 합니다.") }
            guard bytes > 0 else { return String(localized: "모델 파일 크기를 확인할 수 없습니다.") }
            let (total, overflow) = bytes.addingReportingOverflow(max(2 * 1024 * 1024 * 1024, bytes / 4))
            guard !overflow else { return String(localized: "모델 메모리 추정치가 지원 범위를 벗어납니다.") }
            needed = total
        }
        guard needed <= physicalBytes, acknowledgesPressure || reclaimableBytes >= needed else { return String(localized: "확인된 여유 메모리가 실행에 필요한 추정치보다 적습니다.") }
        return nil
    }
}
public enum AIHostResources {
    /// Read-only host observation. Free plus volatile purgeable pages is an estimate; inactive anonymous pages are not assumed free.
    public static func current() -> AIHostResourceSnapshot {
        #if canImport(Darwin)
        var raw: Int32 = 0, length = MemoryLayout<Int32>.size
        let pressure: AIHostMemoryPressure
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &raw, &length, nil, 0) == 0 {
            switch raw { case 1: pressure = .normal; case 2: pressure = .warning; case 4: pressure = .critical; default: pressure = .unavailable }
        } else { pressure = .unavailable }
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var stats = vm_statistics64(), count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        var pageSize: vm_size_t = 0
        var available: UInt64?
        if result == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS, pageSize > 0 {
            let pages = UInt64(stats.free_count) + UInt64(stats.purgeable_count)
            let (bytes, overflow) = pages.multipliedReportingOverflow(by: UInt64(pageSize))
            if !overflow { available = bytes }
        }
        return AIHostResourceSnapshot(pressure: pressure, reclaimableBytes: available, physicalBytes: ProcessInfo.processInfo.physicalMemory, sampledUptime: ProcessInfo.processInfo.systemUptime)
        #elseif os(Linux)
        return linuxSnapshot()
        #elseif os(Windows)
        return windowsSnapshot()
        #else
        // Not yet observed on Windows: "unavailable" makes every admission check refuse, so
        // local AI does not start on a guess (it is off by default).
        return AIHostResourceSnapshot(pressure: .unavailable, reclaimableBytes: nil, physicalBytes: ProcessInfo.processInfo.physicalMemory, sampledUptime: ProcessInfo.processInfo.systemUptime)
        #endif
    }
    #if os(Linux)
    /// MemAvailable is the kernel's own estimate of what can be given out without swapping (free plus reclaimable cache); pressure is
    /// the kernel's stall time from /proc/pressure/memory (the "some" share of the last 10 seconds), or, where the kernel has none,
    /// how much of the memory is left.
    public static func linuxSnapshot(meminfo: String? = try? String(contentsOfFile: "/proc/meminfo", encoding: .utf8),
                              pressureFile: String? = try? String(contentsOfFile: "/proc/pressure/memory", encoding: .utf8)) -> AIHostResourceSnapshot {
        let physical = ProcessInfo.processInfo.physicalMemory
        var available: UInt64?
        for line in (meminfo ?? "").split(separator: "\n") where line.hasPrefix("MemAvailable:") {
            if let kilobytes = line.split(separator: " ").dropFirst().first.flatMap({ UInt64($0) }) { available = kilobytes * 1024 }
        }
        var pressure: AIHostMemoryPressure = .unavailable
        if let available {
            if let stall = pressureFile?.split(separator: "\n").first(where: { $0.hasPrefix("some") })?.split(separator: " ")
                .first(where: { $0.hasPrefix("avg10=") }).flatMap({ Double($0.dropFirst(6)) }) {
                pressure = stall >= 40 ? .critical : stall >= 10 ? .warning : .normal
            } else if physical > 0 {
                let share = Double(available) / Double(physical)
                pressure = share < 0.05 ? .critical : share < 0.10 ? .warning : .normal
            }
        }
        return AIHostResourceSnapshot(pressure: pressure, reclaimableBytes: available, physicalBytes: physical, sampledUptime: ProcessInfo.processInfo.systemUptime)
    }
    #endif
    #if os(Windows)
    /// GlobalMemoryStatusEx: ullAvailPhys is what can be given out now (standby and free pages); pressure is how much of the
    /// physical memory is left: under 5% critical, under 10% warning.
    static func windowsSnapshot() -> AIHostResourceSnapshot {
        var status = MEMORYSTATUSEX()
        status.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        guard GlobalMemoryStatusEx(&status) else {
            return AIHostResourceSnapshot(pressure: .unavailable, reclaimableBytes: nil, physicalBytes: ProcessInfo.processInfo.physicalMemory, sampledUptime: ProcessInfo.processInfo.systemUptime)
        }
        let physical = UInt64(status.ullTotalPhys), available = UInt64(status.ullAvailPhys)
        let pressure: AIHostMemoryPressure
        if physical > 0, available <= physical {
            let share = Double(available) / Double(physical)
            pressure = share < 0.05 ? .critical : share < 0.10 ? .warning : .normal
        } else { pressure = .unavailable }
        return AIHostResourceSnapshot(pressure: pressure, reclaimableBytes: physical > 0 && available <= physical ? available : nil, physicalBytes: physical, sampledUptime: ProcessInfo.processInfo.systemUptime)
    }
    #endif
}
