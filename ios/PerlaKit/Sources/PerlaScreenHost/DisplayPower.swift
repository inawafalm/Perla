import CoreGraphics
import CVirtualDisplay
import Foundation
import IOKit.pwr_mgt

/// Makes sure the Mac has a lit screen to stream. A sleeping display isn't
/// "active", so a Mac left on with its screen off reported no displays and the
/// phone saw nothing. Viewing now wakes it, keeps it on while you watch, and
/// with the lid closed (or no monitor at all) adds a virtual screen.
@MainActor
enum DisplayPower {
    /// Displays ready to stream, waking or creating one when needed.
    static func readyDisplays() async -> [PerlaLink.ScreenDisplayInfo] {
        var displays = ScreenDisplays.list()
        let asleep = onlineDisplays().contains { CGDisplayIsAsleep($0) != 0 }
        if displays.isEmpty || asleep {
            wake()
            displays = await waitForDisplays(seconds: 2.5)
        }
        if displays.isEmpty, VirtualScreen.create() {
            displays = await waitForDisplays(seconds: 3)
        }
        return displays
    }

    /// Turns the display on, as touching the keyboard would.
    static func wake() {
        var id: IOPMAssertionID = 0
        if IOPMAssertionDeclareUserActivity("Perla Dev screen viewer" as CFString, kIOPMUserActiveLocal, &id) == kIOReturnSuccess {
            IOPMAssertionRelease(id)
        }
    }

    /// While a phone is watching, the display doesn't idle off (and the
    /// virtual screen isn't torn down).
    static var streaming = false {
        didSet {
            guard streaming != oldValue else { return }
            if streaming {
                VirtualScreen.cancelRemoval()
                var id: IOPMAssertionID = 0
                if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                               IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                               "Perla Dev screen viewer" as CFString, &id) == kIOReturnSuccess {
                    displayAssertion = id
                }
            } else {
                if let id = displayAssertion { IOPMAssertionRelease(id) }
                displayAssertion = nil
                VirtualScreen.removeLater()
            }
        }
    }

    private static var displayAssertion: IOPMAssertionID?

    private static func waitForDisplays(seconds: Double) async -> [PerlaLink.ScreenDisplayInfo] {
        let deadline = Date.now.addingTimeInterval(seconds)
        repeat {
            try? await Task.sleep(for: .milliseconds(200))
            let displays = ScreenDisplays.list()
            if !displays.isEmpty { return displays }
        } while Date.now < deadline
        return []
    }

    private static func onlineDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }
}

/// A large screen no one looks at, for windows the Mac's own display is too
/// small to fit at the phone's size (an upright phone is taller than most
/// Macs). Only the adapted window's part of it is captured, so the extra room
/// costs nothing, and it fits apps with big minimum sizes too.
@MainActor
enum AdaptScreen {
    private static var display: PerlaVirtualDisplay?
    static var displayID: CGDirectDisplayID? { display?.displayID }

    /// The screen, once macOS has laid it out; nil when it can't be made.
    static func ready() async -> CGDirectDisplayID? {
        if display == nil {
            display = PerlaVirtualDisplay.create(withName: "Perla Adapt Screen", serial: 2, width: 2400, height: 2400)
        }
        guard let id = display?.displayID else { return nil }
        let deadline = Date.now.addingTimeInterval(4)
        while Date.now < deadline {
            if isLaidOut(id) { return id }
            try? await Task.sleep(for: .milliseconds(100))
        }
        remove()
        return nil
    }

    private static func isLaidOut(_ id: CGDirectDisplayID) -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success else { return false }
        guard ids.prefix(Int(count)).contains(id), CGDisplayBounds(id).width >= 2400 else { return false }
        // It starts out at 1x before Retina applies; captured then, a window looks soft.
        return (CGDisplayCopyDisplayMode(id)?.pixelWidth ?? 0) >= 4800
    }

    /// macOS moves anything left on it back to a real display.
    static func remove() {
        display = nil
    }
}

/// The software screen used when no real one is lit.
@MainActor
enum VirtualScreen {
    static let name = "Perla Virtual Screen"
    private static var display: PerlaVirtualDisplay?
    private static var removal: DispatchWorkItem?

    static var displayID: CGDirectDisplayID? { display?.displayID }

    /// Laptop-sized; macOS draws it at Retina resolution.
    static func create() -> Bool {
        if display != nil { return true }
        display = PerlaVirtualDisplay.create(withName: name, serial: 1, width: 1470, height: 956)
        if display != nil { log("perla: no lit display, added \(name)") }
        return display != nil
    }

    /// A while after the last viewer leaves, so switching or reconnecting
    /// doesn't make windows jump between screens.
    static func removeLater() {
        guard display != nil else { return }
        removal?.cancel()
        let work = DispatchWorkItem {
            MainActor.assumeIsolated {
                removal = nil
                guard !DisplayPower.streaming, display != nil else { return }
                display = nil
                log("perla: removed \(name)")
            }
        }
        removal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 120, execute: work)
    }

    static func cancelRemoval() {
        removal?.cancel()
        removal = nil
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
