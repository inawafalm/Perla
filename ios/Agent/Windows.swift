import AppKit
import ImageIO
import PerlaKit
import ScreenCaptureKit
import UniformTypeIdentifiers

/// The Mac's open windows, for the phone's window picker.
enum Windows {
    /// System chrome that owns "windows" nobody wants to open.
    private static let hidden: Set<String> = [
        "com.apple.dock", "com.apple.controlcenter", "com.apple.WindowManager",
        "com.apple.notificationcenterui", "com.apple.Spotlight", "com.apple.systemuiserver",
    ]

    static func list() async throws -> WindowList {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        } catch {
            throw AgentError("Allow Screen Recording for perladev-agent on the Mac to see its windows.")
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let frontmost = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }

        // SCShareableContent has no z-order; the window server list does.
        let order = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        var rank: [UInt32: Int] = [:]
        for (index, info) in order.enumerated() {
            if let number = info[kCGWindowNumber as String] as? UInt32, rank[number] == nil { rank[number] = index }
        }

        let windows = content.windows
            .filter { window in
                guard let app = window.owningApplication, window.windowLayer == 0,
                      window.frame.width >= 160, window.frame.height >= 100,
                      app.processID != me, !hidden.contains(app.bundleIdentifier) else { return false }
                return true
            }
            .sorted { (rank[$0.windowID] ?? .max) < (rank[$1.windowID] ?? .max) }
            .prefix(40)

        let thumbnails = await withTaskGroup(of: (UInt32, Data?).self) { group in
            for window in windows {
                group.addTask { (window.windowID, await thumbnail(of: window)) }
            }
            var result: [UInt32: Data] = [:]
            for await (id, data) in group { result[id] = data }
            return result
        }

        var icons: [String: Data] = [:]
        for window in windows {
            guard let app = window.owningApplication, icons[app.bundleIdentifier] == nil,
                  let icon = NSRunningApplication(processIdentifier: app.processID)?.icon,
                  let png = png(icon, side: 64) else { continue }
            icons[app.bundleIdentifier] = png
        }

        let list = windows.map { window in
            let app = window.owningApplication
            return MacWindow(id: window.windowID, app: app?.applicationName ?? "App",
                             bundleID: app?.bundleIdentifier,
                             title: window.title.flatMap { $0.isEmpty ? nil : $0 },
                             width: window.frame.width, height: window.frame.height,
                             thumbnail: thumbnails[window.windowID],
                             isFrontmost: app?.processID == frontmost)
        }
        return WindowList(windows: Array(list), icons: icons)
    }

    private static func thumbnail(of window: SCWindow) async -> Data? {
        let config = SCStreamConfiguration()
        let scale = 480 / max(window.frame.width, window.frame.height)
        config.width = max(Int(window.frame.width * scale), 2)
        config.height = max(Int(window.frame.height * scale), 2)
        config.showsCursor = false
        let filter = SCContentFilter(desktopIndependentWindow: window)
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        else { return nil }
        return encode(image, type: .jpeg, quality: 0.6)
    }

    static func png(_ image: NSImage, side: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        return rep.cgImage.flatMap { encode($0, type: .png, quality: 1) }
    }

    private static func encode(_ image: CGImage, type: UTType, quality: Double) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
