import Foundation
import Darwin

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
    }
}
