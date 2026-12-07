import CryptoKit
import Foundation
import IOKit
import IOKit.ps
import PerlaKit

enum Files {
    static func list(_ raw: String) throws -> [FileEntry] {
        let path = try PathPolicy.resolve(raw)
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let urls = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys)
        return urls.compactMap { url in
            guard url.lastPathComponent != ".DS_Store" else { return nil }
            let v = try? url.resourceValues(forKeys: Set(keys))
            return FileEntry(name: url.lastPathComponent, path: url.path, isDirectory: v?.isDirectory ?? false,
                             size: Int64(v?.fileSize ?? 0), modified: v?.contentModificationDate)
        }.sorted {
            $0.isDirectory != $1.isDirectory ? $0.isDirectory
                : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    static func read(_ raw: String) throws -> FileContent {
        let path = try PathPolicy.resolve(raw)
        let limit = 2 * 1024 * 1024
        guard let handle = FileHandle(forReadingAtPath: path) else { throw AgentError("Can't open \(path)") }
        defer { try? handle.close() }
        let data = handle.readData(ofLength: limit + 1)
        if data.prefix(8192).contains(0) {
            return FileContent(path: path, text: "", isBinary: true, truncated: false)
        }
        let truncated = data.count > limit
        let body = data.prefix(limit)
        let text = String(data: body, encoding: .utf8) ?? String(decoding: body, as: UTF8.self)
        return FileContent(path: path, text: text, isBinary: false, truncated: truncated)
    }

    static func write(_ raw: String, content: String) throws {
        let path = try PathPolicy.resolve(raw)
        try Data(content.utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

enum SystemInfo {
    static var hostname: String {
        Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    }

    /// This Mac, the same on every phone that pairs with it and after every reinstall.
    /// A hash, so the hardware's own id never leaves the Mac.
    static let machineID: String? = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let hardware = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String else { return nil }
        return SHA256.hash(data: Data("perla-mac:\(hardware)".utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }()

    static func status() -> MacStatus {
        let info = ProcessInfo.processInfo
        var load = [Double](repeating: 0, count: 3)
        getloadavg(&load, 3)

        let disk = try? URL(fileURLWithPath: PathPolicy.home)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])

        let sound = Sound.state()
        return MacStatus(hostname: hostname, osVersion: info.operatingSystemVersionString, uptime: info.systemUptime,
                         load: load, cpuCount: info.activeProcessorCount, memoryUsed: usedMemory(),
                         memoryTotal: info.physicalMemory, diskFree: disk?.volumeAvailableCapacityForImportantUsage ?? 0,
                         diskTotal: Int64(disk?.volumeTotalCapacity ?? 0), tailscaleIP: tailscaleIP(),
                         cpuUsage: cpuUsage(), battery: power?.percent, charging: power?.charging,
                         keepAwake: KeepAwake.isOn, volume: sound?.volume, muted: sound?.muted)
    }

    static func perform(_ action: MacAction) throws {
        switch action {
        case .sleepDisplay:
            let result = try Shell.run("/usr/bin/pmset", ["displaysleepnow"])
            if !result.ok { throw AgentError("Couldn't sleep the display") }
        case .keepAwakeOn: try KeepAwake.start()
        case .keepAwakeOff: KeepAwake.stop()
        case .lock: try Power.lock()
        case .sleep: try Power.systemEvents("sleep")
        case .restart: try Power.systemEvents("restart")
        case .shutDown: try Power.systemEvents("shut down")
        case .mute: try Sound.setMuted(true)
        case .unmute: try Sound.setMuted(false)
        case .playPause: Sound.mediaKey(16)
        case .nextTrack: Sound.mediaKey(17)
        case .previousTrack: Sound.mediaKey(18)
        }
    }

    // CPU ticks from the previous call; usage is the busy share since then.
    private static let cpuLock = NSLock()
    nonisolated(unsafe) private static var lastTicks: (busy: UInt64, total: UInt64)?

    private static func cpuUsage() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        let now = (busy: user + system + nice, total: user + system + nice + idle)
        cpuLock.lock()
        defer { cpuLock.unlock() }
        let previous = lastTicks
        lastTicks = now
        // First call: average since boot is better than nothing.
        guard let previous, now.total > previous.total else { return Double(now.busy) / Double(max(now.total, 1)) }
        return Double(now.busy - previous.busy) / Double(now.total - previous.total)
    }

    private static var power: (percent: Int, charging: Bool)? {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else { return nil }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let max = description[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            let charging = (description[kIOPSIsChargingKey] as? Bool)
                ?? (description[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
            return (current * 100 / max, charging)
        }
        return nil
    }

    /// Active + wired + compressed pages, roughly what Activity Monitor calls "Memory Used".
    private static func usedMemory() -> UInt64 {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pages = UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return pages * UInt64(vm_kernel_page_size)
    }

    /// The CLI on PATH, or the one inside the Mac App Store build.
    private static var tailscaleTools: [String] {
        ["tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"].filter {
            $0.hasPrefix("/") ? FileManager.default.isExecutableFile(atPath: $0) : Shell.which($0) != nil
        }
    }

    static func tailscaleIP() -> String? {
        for tool in tailscaleTools {
            guard let result = try? Shell.run(tool, ["ip", "-4"]), result.ok else { continue }
            let ip = result.stdout.split(separator: "\n").first.map(String.init)
            if let ip, !ip.isEmpty { return ip }
        }
        return nil
    }

    /// nil when no Tailscale CLI answers. Can take seconds, so never on a queue that serves people.
    static func tailscaleStatus() -> TailscaleStatus? {
        for tool in tailscaleTools {
            guard let result = try? Shell.run(tool, ["status", "--json"], timeout: 5), result.ok,
                  let status = TailscaleStatus(json: Data(result.stdout.utf8))
            else { continue }
            return status
        }
        return nil
    }

    /// The MagicDNS name, e.g. my-mac.tailnet-123.ts.net.
    static func tailscaleDNSName() -> String? {
        tailscaleStatus()?.dnsName
    }
}

/// Keeps the Mac (and its display) awake while on, via `caffeinate`, which
/// exits by itself if the agent goes away.
enum KeepAwake {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var process: Process?

    static var isOn: Bool {
        lock.lock(); defer { lock.unlock() }
        return process?.isRunning ?? false
    }

    static func start() throws {
        lock.lock(); defer { lock.unlock() }
        if process?.isRunning == true { return }
        let caffeinate = Process()
        caffeinate.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        caffeinate.arguments = ["-di", "-w", "\(ProcessInfo.processInfo.processIdentifier)"]
        try caffeinate.run()
        process = caffeinate
    }

    static func stop() {
        lock.lock(); defer { lock.unlock() }
        process?.terminate()
        process = nil
    }
}
