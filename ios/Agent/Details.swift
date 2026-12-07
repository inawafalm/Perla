import Foundation
import IOKit
import IOKit.ps
import PerlaKit

/// What the Mac page shows when you open a metric tile.
enum Details {
    static func current() -> MacDetails {
        let rates = networkRates()
        return MacDetails(memory: memory(), volumes: volumes(), battery: battery(),
                          downloadRate: rates.down, uploadRate: rates.up, thermal: thermal())
    }

    /// Roughly Activity Monitor's memory breakdown.
    private static func memory() -> MacDetails.Memory {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        let page = UInt64(vm_kernel_page_size)
        let app = (UInt64(stats.internal_page_count) - UInt64(stats.purgeable_count)) * page
        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        return MacDetails.Memory(app: app, wired: UInt64(stats.wire_count) * page,
                                 compressed: UInt64(stats.compressor_page_count) * page,
                                 cached: (UInt64(stats.external_page_count) + UInt64(stats.purgeable_count)) * page,
                                 free: UInt64(stats.free_count) * page, swapUsed: swap.xsu_used)
    }

    private static func volumes() -> [MacDetails.Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), let total = values.volumeTotalCapacity, total > 0
            else { return nil }
            return MacDetails.Volume(name: values.volumeName ?? url.lastPathComponent, path: url.path,
                                     free: values.volumeAvailableCapacityForImportantUsage ?? 0, total: Int64(total))
        }
    }

    private static func battery() -> MacDetails.Battery? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanaged?.takeRetainedValue() as? [String: Any] else { return nil }
        // Newer Macs keep the capacities inside BatteryData.
        let data = props["BatteryData"] as? [String: Any] ?? [:]
        let design = props["DesignCapacity"] as? Int ?? data["DesignCapacity"] as? Int
        let full = props["AppleRawMaxCapacity"] as? Int ?? props["NominalChargeCapacity"] as? Int
            ?? data["NominalChargeCapacity"] as? Int ?? data["FullChargeCapacity"] as? Int
        let health = design.flatMap { d in full.map { min(100, $0 * 100 / max(d, 1)) } }
        let charging = props["IsCharging"] as? Bool ?? false
        let remaining = (charging ? props["AvgTimeToFull"] : props["AvgTimeToEmpty"]) as? Int
        let adapter = (props["AdapterDetails"] as? [String: Any])?["Watts"] as? Int
        return MacDetails.Battery(cycleCount: props["CycleCount"] as? Int, health: health,
                                  minutesRemaining: remaining.flatMap { $0 > 0 && $0 < 65535 ? $0 : nil },
                                  adapterWatts: adapter)
    }

    private static func thermal() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "nominal"
        }
    }

    // Byte counters from the previous call; rates are the change since then.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lastBytes: (down: UInt64, up: UInt64, at: Date)?

    private static func networkRates() -> (down: Double, up: Double) {
        var down: UInt64 = 0, up: UInt64 = 0
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0 {
            var cursor = list
            while let entry = cursor {
                let name = String(cString: entry.pointee.ifa_name)
                if entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), name.hasPrefix("en"),
                   let data = entry.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                    down += UInt64(data.pointee.ifi_ibytes)
                    up += UInt64(data.pointee.ifi_obytes)
                }
                cursor = entry.pointee.ifa_next
            }
            freeifaddrs(list)
        }
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        let previous = lastBytes
        lastBytes = (down, up, now)
        guard let previous, now > previous.at, down >= previous.down, up >= previous.up else { return (0, 0) }
        let seconds = now.timeIntervalSince(previous.at)
        return (Double(down - previous.down) / seconds, Double(up - previous.up) / seconds)
    }
}
