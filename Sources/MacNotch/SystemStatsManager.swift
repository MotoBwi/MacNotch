import Darwin
import Foundation

/// Samples live network throughput (en* interfaces) and total CPU usage.
/// Triggers a peek when CPU stays >= 90% for 16+ seconds.
@MainActor
final class SystemStatsManager: ObservableObject {
    @Published private(set) var downloadRate = "0 KB/s"
    @Published private(set) var uploadRate = "0 KB/s"
    @Published private(set) var cpuPercent = 0
    @Published private(set) var spikeCount = 0

    private var timer: Timer?
    private var prevNetBytes: (rx: UInt64, tx: UInt64, at: Date)?
    private var prevCPUTicks: (active: UInt64, total: UInt64)?
    private var highCPUStreak = 0
    private var lastSpikeAlert = Date.distantPast

    init() {
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    private func sample() {
        sampleNetwork()
        sampleCPU()
    }

    private func sampleNetwork() {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return }
        defer { freeifaddrs(ifaddr) }

        var rx: UInt64 = 0
        var tx: UInt64 = 0
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let current = ptr {
            let addr = current.pointee
            if let namePtr = addr.ifa_name,
               let sa = addr.ifa_addr, sa.pointee.sa_family == UInt8(AF_LINK),
               let data = addr.ifa_data {
                let name = String(cString: namePtr)
                if name.hasPrefix("en") {
                    let ifData = data.assumingMemoryBound(to: if_data.self).pointee
                    rx &+= UInt64(ifData.ifi_ibytes)
                    tx &+= UInt64(ifData.ifi_obytes)
                }
            }
            ptr = addr.ifa_next
        }

        let now = Date()
        if let prev = prevNetBytes {
            let dt = max(now.timeIntervalSince(prev.at), 0.1)
            let dRx = rx >= prev.rx ? Double(rx - prev.rx) / dt : 0
            let dTx = tx >= prev.tx ? Double(tx - prev.tx) / dt : 0
            downloadRate = Self.formatRate(dRx)
            uploadRate = Self.formatRate(dTx)
        }
        prevNetBytes = (rx, tx, now)
    }

    private func sampleCPU() {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0

        let err = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &cpuInfo,
            &numCPUInfo
        )
        guard err == KERN_SUCCESS, let cpuInfo else { return }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: cpuInfo), size)
        }

        var active: UInt64 = 0
        var total: UInt64 = 0
        for i in 0..<Int(cpuCount) {
            let base = i * Int(CPU_STATE_MAX)
            let user = UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_USER)]))
            let system = UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_SYSTEM)]))
            let nice = UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_NICE)]))
            let idle = UInt64(bitPattern: Int64(cpuInfo[base + Int(CPU_STATE_IDLE)]))
            active &+= user &+ system &+ nice
            total &+= user &+ system &+ nice &+ idle
        }

        if let prev = prevCPUTicks, total > prev.total {
            let dActive = Double(active - prev.active)
            let dTotal = Double(total - prev.total)
            let pct = Int((dActive / dTotal * 100).rounded())
            cpuPercent = min(max(pct, 0), 100)

            if cpuPercent >= 90 {
                highCPUStreak += 1
                if highCPUStreak >= 8, Date().timeIntervalSince(lastSpikeAlert) >= 120 {
                    lastSpikeAlert = Date()
                    highCPUStreak = 0
                    spikeCount += 1
                }
            } else {
                highCPUStreak = 0
            }
        }
        prevCPUTicks = (active, total)
    }

    private static func formatRate(_ bytesPerSec: Double) -> String {
        if bytesPerSec >= 1_048_576 {
            return String(format: "%.1f MB/s", bytesPerSec / 1_048_576)
        }
        return String(format: "%.0f KB/s", bytesPerSec / 1024)
    }
}
