import AppKit
import ApplicationServices

/// "Adapt": one Mac window resized to the viewer's screen and streamed alone.
/// Uses the Accessibility API (the same grant remote input needs) to move and
/// resize the window; the original frame comes back when adapting ends.
///
/// All frames are global points with a top-left origin, the space AX and
/// CGDisplayBounds share.
@MainActor
final class WindowFocus {
    let appName: String
    let title: String?
    /// CGWindowID, when the window server tells us.
    let windowID: CGWindowID?
    private let window: AXUIElement
    private let pid: pid_t
    private let originalFrame: CGRect?
    /// A plain title bar, left out of the stream so the content fills the
    /// phone. Zero for everything else: apps like Xcode or a browser keep
    /// tabs and buttons up there.
    private let titleBarHeight: CGFloat

    /// Terminals with an ordinary title bar and nothing useful in it.
    private static let plainTitleBarApps: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
    ]

    enum Failure: LocalizedError {
        case noAccessibility, noWindow, windowGone

        var errorDescription: String? {
            switch self {
            case .noAccessibility: "Allow Accessibility for perladev-agent on the Mac to adapt windows."
            case .noWindow: "No window to adapt. Tap the window you want first."
            case .windowGone: "That window isn't open anymore."
            }
        }
    }

    /// The focused window of the frontmost app: whatever the viewer last tapped.
    static func frontmost() throws -> WindowFocus {
        guard AXIsProcessTrusted() else { throw Failure.noAccessibility }
        guard let app = NSWorkspace.shared.frontmostApplication else { throw Failure.noWindow }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        let window = element.copy(kAXFocusedWindowAttribute, as: AXUIElement.self)
            ?? element.copy(kAXMainWindowAttribute, as: AXUIElement.self)
            ?? element.copy(kAXWindowsAttribute, as: [AXUIElement].self)?.first
        guard let window else { throw Failure.noWindow }
        return WindowFocus(window: window, pid: app.processIdentifier, appName: app.localizedName ?? "App")
    }

    /// A window picked on the phone, by CGWindowID.
    static func window(_ id: CGWindowID) throws -> WindowFocus {
        guard AXIsProcessTrusted() else { throw Failure.noAccessibility }
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t
        else { throw Failure.windowGone }
        let windows = AXUIElementCreateApplication(pid).copy(kAXWindowsAttribute, as: [AXUIElement].self) ?? []
        var match = windows.first { $0.windowID == id }
        if match == nil, let bounds = info[kCGWindowBounds as String] as? NSDictionary,
           let frame = CGRect(dictionaryRepresentation: bounds) {
            match = windows.first { $0.frame == frame }
        }
        guard let match else { throw Failure.windowGone }
        if match.copy(kAXMinimizedAttribute, as: Bool.self) == true {
            AXUIElementSetAttributeValue(match, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName
            ?? info[kCGWindowOwnerName as String] as? String ?? "App"
        return WindowFocus(window: match, pid: pid, appName: name)
    }

    private init(window: AXUIElement, pid: pid_t, appName: String) {
        self.window = window
        self.pid = pid
        self.appName = appName
        windowID = window.windowID
        title = window.copy(kAXTitleAttribute, as: String.self).flatMap { $0.isEmpty ? nil : $0 }
        originalFrame = window.frame
        titleBarHeight = Self.titleBarHeight(of: window, pid: pid)
    }

    /// What gets streamed: the window minus its title bar. Nil once it's gone.
    var contentFrame: CGRect? {
        guard var frame = window.frame else { return nil }
        frame.origin.y += titleBarHeight
        frame.size.height -= titleBarHeight
        return frame
    }

    /// The traffic lights sit centered in the title bar.
    private static func titleBarHeight(of window: AXUIElement, pid: pid_t) -> CGFloat {
        guard let bundleID = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
              plainTitleBarApps.contains(bundleID),
              let top = window.frame?.minY,
              let button = window.copy(kAXCloseButtonAttribute, as: AXUIElement.self)?.frame
        else { return 0 }
        let height = ((button.midY - top) * 2).rounded()
        return (16...44).contains(height) ? height : 0
    }

    /// Resizes the window to `size` points (shrunk to fit, keeping its shape),
    /// centers it on the display and brings it to the front. `size` is the
    /// content: a title bar left out of the stream is added on top. Returns the
    /// content frame the app actually accepted; terminals snap to their
    /// character grid.
    func fit(_ size: CGSize, on displayID: CGDirectDisplayID) async -> CGRect? {
        if window.copy("AXFullScreen", as: Bool.self) == true {
            AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
        }
        let area = Self.usableArea(of: displayID)
        let shrink = min(1, area.width / max(size.width, 1), (area.height - titleBarHeight) / max(size.height, 1))
        let target = CGSize(width: (size.width * shrink).rounded(),
                            height: (size.height * shrink).rounded() + titleBarHeight)
        let origin = CGPoint(x: (area.midX - target.width / 2).rounded(), y: (area.midY - target.height / 2).rounded())
        // Position, size, position: some apps clamp one against the other.
        window.set(kAXPositionAttribute, origin)
        window.set(kAXSizeAttribute, target)
        window.set(kAXPositionAttribute, origin)
        // Moving to another display, the first size is still limited by the old
        // one until the move lands. A small miss is a terminal's character grid.
        for _ in 0..<3 {
            guard let frame = window.frame,
                  frame.width < target.width - 40 || frame.height < target.height - 40 else { break }
            try? await Task.sleep(for: .milliseconds(150))
            window.set(kAXSizeAttribute, target)
            window.set(kAXPositionAttribute, origin)
        }
        raise()
        return contentFrame
    }

    /// Whether `size` fits on the display at full size, title bar included.
    func fits(_ size: CGSize, on displayID: CGDirectDisplayID) -> Bool {
        let area = Self.usableArea(of: displayID)
        return size.width <= area.width && size.height + titleBarHeight <= area.height
    }


    func raise() {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    func restore() {
        guard let originalFrame else { return }
        window.set(kAXSizeAttribute, originalFrame.size)
        window.set(kAXPositionAttribute, originalFrame.origin)
    }

    /// The display minus the menu bar and Dock.
    private static func usableArea(of displayID: CGDirectDisplayID) -> CGRect {
        let bounds = CGDisplayBounds(displayID)
        let screen = NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
        // NSScreen doesn't update without an app event loop, so a display added
        // since launch isn't in it: leave room for its menu bar.
        guard let screen, let primary = NSScreen.screens.first else {
            return CGRect(x: bounds.minX, y: bounds.minY + 44, width: bounds.width, height: bounds.height - 44)
        }
        // Cocoa's bottom-left origin → global top-left.
        let visible = screen.visibleFrame
        return CGRect(x: visible.minX, y: primary.frame.maxY - visible.maxY,
                      width: visible.width, height: visible.height)
    }
}

/// Private but long-stable: the CGWindowID behind an AX window.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

private extension AXUIElement {
    var windowID: CGWindowID? {
        var id = CGWindowID(0)
        return _AXUIElementGetWindow(self, &id) == .success && id != 0 ? id : nil
    }

    func copy<T>(_ attribute: String, as _: T.Type) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    var frame: CGRect? {
        var position = CGPoint.zero, size = CGSize.zero
        guard let p = copy(kAXPositionAttribute, as: AXValue.self), AXValueGetValue(p, .cgPoint, &position),
              let s = copy(kAXSizeAttribute, as: AXValue.self), AXValueGetValue(s, .cgSize, &size)
        else { return nil }
        return CGRect(origin: position, size: size)
    }

    func set(_ attribute: String, _ point: CGPoint) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) { AXUIElementSetAttributeValue(self, attribute as CFString, value) }
    }

    func set(_ attribute: String, _ size: CGSize) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(self, attribute as CFString, value) }
    }
}
