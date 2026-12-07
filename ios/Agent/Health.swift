import Darwin
import Foundation

/// A safety net: if the agent ever runs away (a busy loop, a leak), it quits on its own so
/// Perla starts a fresh one within seconds, instead of eating the Mac for hours.
///
/// It checks every 30 seconds. CPU must stay high for three checks in a row, so a burst such
/// as starting a screen stream never counts; memory and open files count at once.
enum Health {
    static let interval: TimeInterval = 30
    /// Average CPU over a check, where 100 is one core. Screen streaming stays well under this.
    static let cpuLimit = 250.0
    static let strikesAllowed = 3
    static let memoryLimit: UInt64 = 2 << 30
    static let fileLimit = 2000

    private static var timer: DispatchSourceTimer?

    static func watch() {
        var last = cpuSeconds()
        var strikes = 0
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(5))
        timer.setEventHandler {
            let now = cpuSeconds()
            let cpu = (now - last) / interval * 100
            last = now
            strikes = cpu > cpuLimit ? strikes + 1 : 0
            let memory = residentBytes(), files = openFiles()
            let problem: String? =
                if strikes >= strikesAllowed { "CPU at \(Int(cpu))% for \(strikes * Int(interval)) s" }
                else if memory > memoryLimit { "memory at \(memory >> 20) MB" }
                else if files > fileLimit { "\(files) open files" }
                else { nil }
            guard let problem else { return }
            log("health: \(problem); quitting so Perla starts a fresh agent")
            exit(70)
        }
        timer.resume()
        Self.timer = timer
    }

    /// User plus system time this process has used, in seconds.
    static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }

    static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    static func openFiles() -> Int {
        let size = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
        return size > 0 ? Int(size) / MemoryLayout<proc_fdinfo>.size : 0
    }
}
