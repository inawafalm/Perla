import Foundation
import AppKit
import ApplicationServices

/// TCC state for screen streaming: Screen Recording (capture) and
/// Accessibility (CGEvent input injection).
///
/// Neither permission uses an Info.plist usage-description key or an
/// entitlement — both prompts are system-authored, and the app is
/// unsandboxed. Do not "fix" this by adding INFOPLIST_KEY_* strings;
/// there are none for these two.
///
/// macOS quirk: a Screen Recording grant only takes effect after the app
/// relaunches. We track whether we requested it this run so the UI can show
/// "granted — restart Perla Link" instead of looking broken.
nonisolated enum ScreenPermissions {
    enum Status: Equatable, Sendable {
        case granted
        case notGranted
        /// The user granted in System Settings this run, but the process
        /// still sees the old state — needs an app relaunch.
        case grantedNeedsRestart
    }

    /// Set when we fire the system prompt / deep link this run.
    /// nonisolated(unsafe): only flipped from the main thread (chip taps).
    nonisolated(unsafe) private static var requestedScreenRecordingThisRun = false

    static func screenRecordingStatus() -> Status {
        if CGPreflightScreenCaptureAccess() { return .granted }
        return requestedScreenRecordingThisRun ? .grantedNeedsRestart : .notGranted
    }

    static func accessibilityStatus() -> Status {
        AXIsProcessTrusted() ? .granted : .notGranted
    }

    /// First call ever shows the system prompt; later calls return false
    /// immediately, so we chain into the Settings deep link.
    static func requestScreenRecording() {
        requestedScreenRecordingThisRun = true
        if !CGRequestScreenCaptureAccess() {
            openSettings(pane: "Privacy_ScreenCapture")
        }
    }

    static func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(opts) {
            openSettings(pane: "Privacy_Accessibility")
        }
    }

    private static func openSettings(pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }
}
