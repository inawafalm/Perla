import Foundation
import PerlaKit
import Observation
import SwiftTerm
import UIKit

/// A small read-only copy of a terminal, for maps of a tab's panes. It only observes: it never
/// types and never resizes, and draws the terminal's real grid shrunk to fit its box, but never
/// smaller than can be read: then it shows the part around the cursor, where the news is. Each one
/// keeps no scrollback and asks for no history, so several can run at once.
@MainActor
final class HerdrMirror: NSObject, TerminalViewDelegate {
    let address: String
    let view: TerminalView
    private weak var store: HerdrStore?
    private weak var host: UIView?
    private var attachment: HerdrStore.Attachment?
    private var isAttaching = false
    private var token = 0
    private var resetToken = 0
    private var attachedGeneration = 0
    private var grid: HerdrGrid?
    private var isTracking = false
    private var isCropped = false
    private var followTask: Task<Void, Never>?

    /// Smallest text a card draws. A big Mac grid in a small card shows only part of itself instead.
    static let smallestReadableSize: CGFloat = 5

    init(address: String, store: HerdrStore) {
        self.address = address
        self.store = store
        var options = TerminalOptions.default
        options.scrollback = 0
        options.cursorStyle = .steadyBlock
        view = TerminalView(frame: CGRect(x: 0, y: 0, width: 10, height: 10), font: HerdrCell.font(4), options: options)
        super.init()
        view.terminalDelegate = self
        view.isUserInteractionEnabled = false
        view.inputAccessoryView = nil
        view.showsVerticalScrollIndicator = false
        view.showsHorizontalScrollIndicator = false
        view.contentInsetAdjustmentBehavior = .never
        view.isAccessibilityElement = false
    }

    func show(in host: UIView) {
        if view.superview !== host {
            view.removeFromSuperview()
            host.addSubview(view)
        }
        self.host = host
        if !isTracking {
            isTracking = true
            track()
        }
        layout()
        connect()
    }

    func hide(from host: UIView) {
        guard self.host === host else { return }
        self.host = nil
        token += 1
        if let attachment { attachment.connection.close(channel: attachment.channel) }
        attachment = nil
    }

    /// The whole grid, as large as fits, centered. Too big a grid to read that way: at the smallest
    /// readable size from the left, as far down as keeps the cursor in view.
    func layout() {
        guard let host, host.bounds.width > 4, host.bounds.height > 4 else { return }
        let record = store?.terminals[address]
        let grid = grid ?? record.map { HerdrGrid(cols: $0.cols, rows: $0.rows) } ?? HerdrGrid(cols: 80, rows: 24)
        let room = host.bounds.size
        let scale = host.window?.screen.scale ?? view.traitCollection.displayScale
        let wide = HerdrCell.fontSize(fitting: grid.cols, in: room.width, largest: 13, smallest: 1, scale: scale)
        // Rows fit too: a cell is about 1.2 times as tall as the font.
        var fontSize = min(wide, max(1, (room.height / CGFloat(grid.rows) / 1.25 * 4).rounded(.down) / 4))
        while fontSize > 1, CGFloat(grid.rows) * HerdrCell.size(fontSize, scale: scale).height > room.height { fontSize -= 0.25 }
        fontSize = max(fontSize, Self.smallestReadableSize)
        let cell = HerdrCell.size(fontSize, scale: scale)
        let size = HerdrCell.frame(for: grid, cell: cell, room: room)
        var origin = CGPoint(x: max(0, (room.width - size.width) / 2), y: 0)
        isCropped = size.width > room.width + 1 || size.height > room.height + 1
        if size.height > room.height {
            let cursor = CGFloat(min(view.terminalStateSnapshot().cursor.row + 2, grid.rows)) * cell.height
            origin.y = max(room.height - size.height, min(0, room.height - cursor))
        }
        HerdrCell.apply(fontSize: fontSize, frame: CGRect(origin: origin, size: size), to: view)
    }

    private func connect() {
        guard attachment == nil, !isAttaching, let host, host.bounds.width > 4, let store, store.isConnected else { return }
        let record = store.terminals[address]
        guard record?.isLive != false else { return }
        let size = grid ?? record.map { HerdrGrid(cols: $0.cols, rows: $0.rows) } ?? HerdrGrid(cols: 80, rows: 24)
        token += 1
        let mine = token
        isAttaching = true
        Task { [weak self, address] in
            do {
                let attachment = try await store.attach(address, cols: size.cols, rows: size.rows, observe: true, history: 0, resumed: false) { [weak self] kind, payload in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.receive(kind, payload, token: mine) }
                    }
                }
                guard let self, mine == self.token, self.host != nil else {
                    attachment.connection.close(channel: attachment.channel)
                    self?.isAttaching = false
                    return
                }
                self.isAttaching = false
                self.attachment = attachment
                self.attachedGeneration = store.generation
            } catch {
                self?.isAttaching = false
            }
        }
    }

    private func receive(_ kind: HerdrFrame, _ payload: Data, token mine: Int) {
        guard mine == token else { return }
        if resetToken != mine, kind == .data || kind == .resize {
            resetToken = mine
            view.feed(text: "\u{1b}c")
        }
        switch kind {
        case .resize:
            guard let grid = HerdrGrid(frame: payload) else { return }
            self.grid = grid
            layout()
        case .data:
            view.feed(byteArray: ArraySlice(payload))
            if isCropped { followCursor() }
        case .close:
            attachment = nil
        default:
            break
        }
    }

    /// Keeps the cursor in view of a cropped grid, at most four times a second.
    private func followCursor() {
        guard followTask == nil else { return }
        followTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            self?.followTask = nil
            self?.layout()
        }
    }

    private func track() {
        withObservationTracking {
            _ = store?.generation
            _ = store?.terminals[address]
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard self.host != nil else {
                        self.isTracking = false
                        return
                    }
                    self.storeChanged()
                    self.track()
                }
            }
        }
    }

    private func storeChanged() {
        guard let store else { return }
        if attachment != nil, attachedGeneration != store.generation { attachment = nil }
        if attachment == nil { return connect() }
        // Without grid frames on this path, follow the size events and repaint.
        guard attachment?.resizeNotifications == false, let record = store.terminals[address] else { return }
        let recordGrid = HerdrGrid(cols: record.cols, rows: record.rows)
        guard recordGrid != grid else { return }
        grid = recordGrid
        token += 1
        if let attachment { attachment.connection.close(channel: attachment.channel) }
        attachment = nil
        layout()
        connect()
    }

    // MARK: TerminalViewDelegate

    // Watching only: nothing goes back to the program, and the grid is the engine's.
    func send(source: TerminalView, data: ArraySlice<UInt8>) {}
    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
}
