import CoreText
import SwiftTerm
import UIKit

/// A terminal's size in cells.
struct HerdrGrid: Equatable, Sendable {
    var cols: Int
    var rows: Int

    /// From a RESIZE frame: u16 LE cols, u16 LE rows.
    init?(frame payload: Data) {
        guard payload.count >= 4 else { return nil }
        let bytes = [UInt8](payload.prefix(4))
        cols = Int(bytes[0]) | Int(bytes[1]) << 8
        rows = Int(bytes[2]) | Int(bytes[3]) << 8
        guard cols > 0, rows > 0 else { return nil }
    }

    init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
    }

    var frame: Data {
        var payload = Data()
        withUnsafeBytes(of: UInt16(clamping: cols).littleEndian) { payload.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt16(clamping: rows).littleEndian) { payload.append(contentsOf: $0) }
        return payload
    }
}

/// The size of one cell, measured the way SwiftTerm measures it, so a view can be made to hold an exact grid.
enum HerdrCell {
    static func font(_ size: CGFloat) -> UIFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    static func size(_ fontSize: CGFloat, scale: CGFloat) -> CGSize {
        let font = font(fontSize)
        let width = ("W" as NSString).size(withAttributes: [.font: font]).width
        let height = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        return CGSize(width: max(1, (width * scale).rounded() / scale), height: max(1, ceil(height * scale) / scale))
    }

    /// The largest font, at most `largest`, that fits `cols` cells in `width`. Never below `smallest`.
    static func fontSize(fitting cols: Int, in width: CGFloat, largest: CGFloat, smallest: CGFloat, scale: CGFloat) -> CGFloat {
        guard cols > 0, width > 0 else { return largest }
        let perPoint = size(100, scale: 100).width / 100
        // Sizes in quarter points, so small changes in width don't redraw for nothing.
        var candidate = min(largest, (width / (CGFloat(cols) * perPoint) * 4).rounded(.down) / 4)
        while candidate > smallest, CGFloat(cols) * size(candidate, scale: scale).width > width { candidate -= 0.25 }
        return max(smallest, candidate)
    }

    /// Changes a terminal view's font and frame together, so the grid only ever goes straight to
    /// the one these give: no reflow through an in-between size.
    @MainActor
    static func apply(fontSize: CGFloat, frame: CGRect, to view: TerminalView) {
        if abs(view.font.pointSize - fontSize) > 0.01 {
            // With no size, SwiftTerm changes the font without resizing the terminal.
            view.frame = .zero
            view.font = font(fontSize)
        }
        if view.frame != frame { view.frame = frame }
        view.layoutIfNeeded()
    }

    /// A frame that holds exactly `grid` at this cell size, with a sliver of slack so rounding can't lose a column.
    static func frame(for grid: HerdrGrid, cell: CGSize, room: CGSize) -> CGSize {
        let width = CGFloat(grid.cols) * cell.width, height = CGFloat(grid.rows) * cell.height
        let slackX = min(cell.width / 2, max(0.01, room.width - width))
        let slackY = min(cell.height / 2, max(0.01, room.height - height))
        return CGSize(width: width + slackX, height: height + slackY)
    }
}

/// The terminal's text size on this device, set by pinching or from the terminal's menu.
/// Typing draws at this size; watching draws at most this size, smaller when the Mac's grid
/// needs it to fit.
enum HerdrFont {
    static let key = "terminalFontSize"
    static let range: ClosedRange<Double> = 4...24
    static var standard: Double { UIDevice.current.userInterfaceIdiom == .pad ? 14 : 13 }

    @MainActor
    static var size: CGFloat {
        let stored = UserDefaults.standard.double(forKey: key)
        return CGFloat(stored > 0 ? clamped(stored) : standard)
    }

    /// In half points, within the range.
    static func clamped(_ size: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, (size * 2).rounded() / 2))
    }
}

/// Whether a terminal takes this screen's size as soon as it's opened, so its program lays itself out
/// for this screen at once. Off, it's watched at the Mac's size until someone types.
enum HerdrFit {
    static let key = "fitTerminalOnOpen"
    static var onOpen: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}
