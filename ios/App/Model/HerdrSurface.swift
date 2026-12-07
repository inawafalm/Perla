import Foundation
import PerlaKit
import Observation
import SwiftTerm
import UIKit

/// One terminal on this device, joined to the engine while it's on screen. Syncs the way Herdr does:
///
/// - Watching: it observes, drawn at the terminal's real grid (the engine sends it before every
///   repaint), at the text size or smaller, so the whole width fits. Watching never resizes anything.
/// - Typing: it's the active viewer at this screen's own grid at the text size, so the program lays
///   itself out for this screen and typing works like on a laptop. Opening a terminal starts here
///   (`HerdrFit`); with that off, it starts watching and the first key typed takes it over.
/// - When the engine reports a size this device didn't set, another screen took over: back to
///   watching, at the new grid. No prompts either way.
///
/// Either way the scrollback is local: attaching replays the engine's history and live output
/// adds to it, so scrolling back never sends anything to the program while watching.
@MainActor
@Observable
final class HerdrSurface: NSObject, TerminalViewDelegate {
    enum Mode { case watching, typing }

    let address: String
    private(set) var mode = Mode.watching {
        // Only the one typing lets a program that tracks the mouse have taps and drags.
        didSet { view.allowMouseReporting = mode == .typing }
    }
    private(set) var hasEnded = false
    private(set) var problem: String?
    private(set) var isKeyboardUp = false
    /// Scrolled up into history, so it no longer follows new output.
    private(set) var isScrolledBack = false
    /// Sticky modifiers from the key bar, for the next key.
    var isControlLatched = false { didSet { if view.controlModifier != isControlLatched { view.controlModifier = isControlLatched } } }
    var isAltLatched = false { didSet { if view.metaModifier != isAltLatched { view.metaModifier = isAltLatched } } }

    @ObservationIgnored let view: HerdrTerminalView
    @ObservationIgnored private weak var store: HerdrStore?
    @ObservationIgnored private weak var host: UIView?
    @ObservationIgnored private var attachment: HerdrStore.Attachment?
    @ObservationIgnored private var isAttaching = false
    @ObservationIgnored private var token = 0
    @ObservationIgnored private var resetToken = 0
    @ObservationIgnored private var attachedGeneration = 0
    @ObservationIgnored private var hasBeenShown = false
    /// The grid the engine says the terminal has, while watching.
    @ObservationIgnored private var engineGrid: HerdrGrid?
    /// Grids this screen gave the terminal, and when, so its own sizes coming back aren't taken for someone else's.
    @ObservationIgnored private var sentGrids: [(grid: HerdrGrid, at: Date)] = []
    @ObservationIgnored private var lastRecordGrid: HerdrGrid?
    @ObservationIgnored private var pendingInput: [Data] = []
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var isTracking = false
    @ObservationIgnored private var isTallerThanRoom = false
    @ObservationIgnored private var followTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    /// When the app last came back from another app, to take the terminal back at this screen's size.
    @ObservationIgnored private var returnedAt: Date?

    /// Smallest the font gets by itself to fit a wide terminal while watching. Below this it's no
    /// longer readable, so a wider terminal scrolls sideways instead, unless the text size is smaller.
    static let smallestFontSize: CGFloat = 6

    init(address: String, store: HerdrStore) {
        self.address = address
        self.store = store
        var options = TerminalOptions.default
        options.scrollback = 5_000
        #if DEBUG
        // A blinking cursor never lets XCTest see the app as idle.
        if ProcessInfo.processInfo.environment["PERLA_TEST_STEADY_CURSOR"] == "1" { options.cursorStyle = .steadyBlock }
        #endif
        view = HerdrTerminalView(frame: CGRect(x: 0, y: 0, width: 10, height: 10), font: HerdrCell.font(HerdrFont.size), options: options)
        super.init()
        view.terminalDelegate = self
        view.optionAsMetaKey = true
        view.keyboardDismissMode = .interactive
        view.contentInsetAdjustmentBehavior = .never
        // The screen has its own key bar.
        view.inputAccessoryView = nil
        view.enableTapToType()
        view.enableReading()
        // Watching sends nothing, so a swipe only ever scrolls the history.
        view.allowMouseReporting = false
        view.onScroll = { [weak self] in self?.scrollMoved() }
        view.onPinch = { [weak self] size in self?.setFontSize(size) }
        view.onAutomaticReply = { [weak self] bytes in self?.automaticReply(bytes) }
        view.onFocusChange = { [weak self] focused in self?.isKeyboardUp = focused }
        observers = [
            NotificationCenter.default.addObserver(forName: .terminalViewControlModifierReset, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isControlLatched = false }
            },
            NotificationCenter.default.addObserver(forName: .terminalViewMetaModifierReset, object: view, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isAltLatched = false }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appBecameActive() }
            },
        ]
    }

    // MARK: On screen

    /// Shown in `host`, which it fills. Joins the terminal once there's room to draw it.
    func show(in host: UIView) {
        if view.superview !== host {
            view.removeFromSuperview()
            host.addSubview(view)
        }
        guard self.host !== host else { return hostResized() }
        self.host = host
        retries = 0
        problem = nil
        startTracking()
        hostResized()
    }

    /// Off screen: stop streaming. Coming back fetches a fresh screen.
    func hide(from host: UIView) {
        guard self.host === host else { return }
        self.host = nil
        _ = view.resignFirstResponder()
        detach()
        retryTask?.cancel()
        pendingInput = []
    }

    /// The host has a new size, or has one for the first time.
    func hostResized() {
        guard let room = room else { return }
        if attachment == nil, !isAttaching { decideMode(room: room) }
        layout()
        connect()
    }

    private var isOnScreen: Bool { host != nil }

    private var room: CGSize? {
        guard let host, host.bounds.width > 20, host.bounds.height > 20 else { return nil }
        return host.bounds.size
    }

    private var scale: CGFloat { host?.window?.screen.scale ?? view.traitCollection.displayScale }

    /// Before joining: typing again only if the terminal is still at the size this screen would give it.
    /// Otherwise someone else has it, and joining as the active viewer would resize their screen.
    private func decideMode(room: CGSize) {
        defer { hasBeenShown = true }
        guard let store else { return }
        // Opening it fits it to this screen. Agents started on this device have nobody else to ask either way.
        if HerdrFit.onOpen || (!hasBeenShown && store.startedHere.contains(address)) {
            mode = .typing
            return
        }
        guard mode == .typing, pendingInput.isEmpty, let record else { return }
        if HerdrGrid(cols: record.cols, rows: record.rows) != typingGrid(room: room) {
            mode = .watching
            engineGrid = nil
        }
    }

    private func typingGrid(room: CGSize) -> HerdrGrid {
        let cell = HerdrCell.size(HerdrFont.size, scale: scale)
        return HerdrGrid(cols: Int(room.width / cell.width), rows: Int(room.height / cell.height))
    }

    /// Fits the terminal to its host: at the engine's grid while watching, at the host's size while typing.
    func layout() {
        guard let host, let room else { return }
        let scroller = host as? UIScrollView
        switch mode {
        case .typing:
            HerdrCell.apply(fontSize: HerdrFont.size, frame: CGRect(origin: .zero, size: room), to: view)
            scroller?.contentSize = room
        case .watching:
            let grid = engineGrid ?? record.map { HerdrGrid(cols: $0.cols, rows: $0.rows) } ?? currentGrid
            let size = HerdrFont.size
            let fontSize = HerdrCell.fontSize(fitting: grid.cols, in: room.width, largest: size, smallest: min(size, Self.smallestFontSize), scale: scale)
            let cell = HerdrCell.size(fontSize, scale: scale)
            let frame = HerdrCell.frame(for: grid, cell: cell, room: room)
            // Taller than the room (a phone on its side, a fresh 120-row terminal): from the top,
            // moving up only as far as keeps the cursor, where the prompt is, in view.
            isTallerThanRoom = frame.height > room.height
            var top: CGFloat = 0
            if isTallerThanRoom {
                let cursor = CGFloat(min(view.terminalStateSnapshot().cursor.row + 2, grid.rows)) * cell.height
                top = max(room.height - frame.height, min(0, room.height - cursor))
            }
            HerdrCell.apply(fontSize: fontSize, frame: CGRect(x: 0, y: top, width: frame.width, height: frame.height), to: view)
            scroller?.contentSize = CGSize(width: max(room.width, frame.width), height: room.height)
        }
    }

    private var record: HerdrTerminal? { store?.terminals[address] }

    private var currentGrid: HerdrGrid {
        let dimensions = view.terminalDimensions
        return HerdrGrid(cols: max(dimensions.cols, 1), rows: max(dimensions.rows, 1))
    }

    /// Keeps the cursor in view of a grid taller than the room, at most ten times a second.
    private func followCursor() {
        guard followTask == nil else { return }
        followTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(100))
            guard let self else { return }
            self.followTask = nil
            if self.mode == .watching { self.layout() }
        }
    }

    // MARK: Attaching

    private func connect(resumed: Bool = false) {
        guard attachment == nil, !isAttaching, isOnScreen, room != nil, let store, store.isConnected, !hasEnded else { return }
        layout()
        let wanted = mode
        let grid = wanted == .typing ? currentGrid : (engineGrid ?? currentGrid)
        // The size the terminal has now is the one this screen is replacing: events that still
        // carry it, before the new size comes back, aren't another screen taking over. Without
        // this, a size remembered from the last visit made the first stale event look like one,
        // and opening a terminal fell back to watching, shrunk, until something was typed.
        if wanted == .typing { lastRecordGrid = record.map { HerdrGrid(cols: $0.cols, rows: $0.rows) } }
        token += 1
        let mine = token
        isAttaching = true
        Task { [weak self, address] in
            do {
                let attachment = try await store.attach(
                    address, cols: grid.cols, rows: grid.rows, observe: wanted == .watching, history: 1000, resumed: resumed
                ) { [weak self] kind, payload in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.receive(kind, payload, token: mine) }
                    }
                }
                guard let self else { return attachment.connection.close(channel: attachment.channel) }
                self.isAttaching = false
                guard mine == self.token, self.isOnScreen, self.mode == wanted else {
                    attachment.connection.close(channel: attachment.channel)
                    return self.connect()
                }
                self.attachment = attachment
                self.attachedGeneration = store.generation
                self.problem = nil
                self.retries = 0
                if wanted == .typing {
                    if !resumed { self.remember(grid) }
                    self.flushInput()
                } else if !attachment.resizeNotifications {
                    // An older engine on the way: follow the size from its events instead.
                    self.engineGrid = self.record.map { HerdrGrid(cols: $0.cols, rows: $0.rows) }
                    self.layout()
                }
            } catch {
                guard let self else { return }
                self.isAttaching = false
                guard mine == self.token else { return self.connect() }
                self.problem = error.localizedDescription
                self.retryLater()
            }
        }
    }

    private func detach() {
        token += 1
        resizeTask?.cancel()
        if let attachment { attachment.connection.close(channel: attachment.channel) }
        attachment = nil
    }

    private func retryLater() {
        guard retries < 5 else { return }
        retries += 1
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Double(self?.retries ?? 1)))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    private func receive(_ kind: HerdrFrame, _ payload: Data, token mine: Int) {
        guard mine == token else { return }
        if resetToken != mine, kind == .data || kind == .resize {
            // Starts clean: what comes next is the whole screen again.
            resetToken = mine
            view.feed(text: "\u{1b}c")
            view.clearScrollback()
        }
        switch kind {
        case .resize:
            // Applied before the paint that follows it, which is drawn at this grid.
            guard mode == .watching, let grid = HerdrGrid(frame: payload) else { return }
            engineGrid = grid
            layout()
        case .data:
            view.feed(byteArray: ArraySlice(payload))
            if mode == .watching, isTallerThanRoom { followCursor() }
        case .close:
            attachment = nil
            let reason = JSON.parse(payload)?["reason"].string
            // A dropped line leaves the program running: the next connection attaches again.
            if reason == "lost" { return }
            if record?.isLive == false || ["exited", "killed", "server_stop", "finished"].contains(reason ?? "") {
                hasEnded = true
            } else {
                retryLater()
            }
        default:
            break
        }
    }

    // MARK: Following the engine

    /// Watches the store for a new connection and size changes for as long as it's on screen.
    private func startTracking() {
        guard !isTracking else { return }
        isTracking = true
        track()
    }

    private func track() {
        withObservationTracking {
            _ = store?.generation
            _ = store?.isConnected
            _ = record
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.storeChanged()
                    if self.isOnScreen { self.track() } else { self.isTracking = false }
                }
            }
        }
    }

    private func storeChanged() {
        guard isOnScreen, let store else { return }
        let terminal = record
        if hasEnded, terminal?.isLive == true { hasEnded = false }
        if terminal?.isLive == false { hasEnded = true }
        let recordGrid = terminal.map { HerdrGrid(cols: $0.cols, rows: $0.rows) }
        let gridMoved = recordGrid != nil && recordGrid != lastRecordGrid
        lastRecordGrid = recordGrid
        let reconnected = attachedGeneration != 0 && attachedGeneration != store.generation

        // A new connection: the old stream is gone, whatever it said.
        if attachment != nil, reconnected { attachment = nil }
        if attachment == nil {
            guard store.isConnected, !isAttaching, problem == nil || reconnected else { return }
            // Back from another app with fitting on: this screen's size, as when it was opened.
            let retake = HerdrFit.onOpen && returnedAt.map { Date().timeIntervalSince($0) < 30 } == true
            if reconnected, mode == .typing, pendingInput.isEmpty, !retake, let recordGrid, recordGrid != currentGrid {
                // While the line was down, another screen took the terminal.
                mode = .watching
                engineGrid = recordGrid
                return connect()
            }
            // Back as the one typing, but without taking the size until someone types again.
            return connect(resumed: reconnected && mode == .typing && !retake)
        }
        guard gridMoved, let recordGrid else { return }
        switch mode {
        case .typing:
            // Sizes this screen set come back as events too, sometimes late.
            sentGrids.removeAll { Date().timeIntervalSince($0.at) > 4 }
            guard recordGrid != currentGrid, !sentGrids.contains(where: { $0.grid == recordGrid }) else { return }
            // Another screen took over, such as the Mac being clicked: watch it at its grid.
            mode = .watching
            engineGrid = recordGrid
            isControlLatched = false
            isAltLatched = false
            detach()
            connect()
        case .watching:
            guard attachment?.resizeNotifications == false, recordGrid != engineGrid else { return }
            // No grid frames on this path: redraw from a fresh paint at the new grid.
            engineGrid = recordGrid
            detach()
            connect()
        }
    }

    /// Back from another app. While it's away iOS draws the app at other sizes (a folding phone's
    /// outer screen, the app switcher), so the terminal may be at a size this screen never meant:
    /// give it this screen's size again, and with fitting on, take it back from whoever watched it.
    private func appBecameActive() {
        guard isOnScreen, !hasEnded, let room else { return }
        returnedAt = Date()
        let grid = record.map { HerdrGrid(cols: $0.cols, rows: $0.rows) }
        switch mode {
        case .typing:
            let mine = typingGrid(room: room)
            guard grid != mine, let attachment else { return }
            remember(mine)
            attachment.connection.send(channel: attachment.channel, kind: .resize, payload: mine.frame)
        case .watching:
            guard HerdrFit.onOpen, grid != typingGrid(room: room) else { return }
            mode = .typing
            engineGrid = nil
            detach()
            layout()
            connect()
        }
    }

    private func remember(_ grid: HerdrGrid) {
        sentGrids.append((grid, Date()))
        if sentGrids.count > 12 { sentGrids.removeFirst(sentGrids.count - 12) }
    }

    // MARK: Typing

    /// Someone typed. Delivered at once when this screen is the one typing; otherwise it takes
    /// the terminal at this screen's size first and the key follows.
    private func userTyped(_ bytes: Data) {
        guard !hasEnded, !bytes.isEmpty else { return }
        if mode == .typing, let attachment {
            attachment.connection.send(channel: attachment.channel, kind: .data, payload: bytes)
            return
        }
        pendingInput.append(bytes)
        problem = nil
        guard mode == .watching else { return connect() }
        mode = .typing
        engineGrid = nil
        detach()
        layout()
        connect()
    }

    private func flushInput() {
        guard let attachment, !pendingInput.isEmpty else { return }
        for bytes in pendingInput { attachment.connection.send(channel: attachment.channel, kind: .data, payload: bytes) }
        pendingInput = []
    }

    private func automaticReply(_ bytes: [UInt8]) {
        // Only the one typing answers the program; a watcher can't send anything.
        guard mode == .typing, let attachment, !bytes.isEmpty else { return }
        attachment.connection.send(channel: attachment.channel, kind: attachment.automaticInput ? .automaticInput : .data, payload: Data(bytes))
    }

    /// Keys from the key bar, as if typed: the sticky modifiers apply to them, then let go.
    func press(_ bytes: [UInt8]) {
        var keys = bytes
        if isControlLatched, keys.count == 1, let control = Self.control(keys[0]) { keys = [control] }
        if isAltLatched { keys.insert(0x1B, at: 0) }
        isControlLatched = false
        isAltLatched = false
        view.send(keys)
    }

    enum Arrow { case up, down, left, right }

    /// Arrows as the program expects them, in its cursor-key mode.
    func press(_ arrow: Arrow) {
        isControlLatched = false
        isAltLatched = false
        switch arrow {
        case .up: view.sendKeyUp()
        case .down: view.sendKeyDown()
        case .left: view.sendKeyLeft()
        case .right: view.sendKeyRight()
        }
    }

    private static func control(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x40...0x5F: byte - 0x40
        case 0x61...0x7A: byte - 0x60
        case 0x3F: 0x7F
        case 0x20, 0x32: 0
        default: nil
        }
    }

    /// Ready for a hardware keyboard: the terminal takes keys. No software keyboard shows with one attached.
    func focusForHardwareKeyboard() {
        guard isOnScreen, !view.isFirstResponder else { return }
        _ = view.becomeFirstResponder()
    }

    func toggleKeyboard() {
        view.endSelection()
        if view.isFirstResponder { _ = view.resignFirstResponder() } else { _ = view.becomeFirstResponder() }
    }

    // MARK: Reading

    /// A new text size for this device, from a pinch or the menu. Typing gives the terminal this
    /// screen's grid at the new size; watching just redraws.
    func setFontSize(_ size: CGFloat) {
        let size = HerdrFont.clamped(Double(size))
        guard size != Double(HerdrFont.size) else { return }
        UserDefaults.standard.set(size, forKey: HerdrFont.key)
        layout()
    }

    /// Back to the newest output, following it again.
    func scrollToBottom() {
        view.scroll(toPosition: 1)
        scrollMoved()
    }

    private func scrollMoved() {
        let back = view.canScroll && view.scrollPosition < 1
        if back != isScrolledBack { isScrolledBack = back }
    }

    // MARK: TerminalViewDelegate

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        userTyped(Data(data))
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard mode == .typing, newCols > 0, newRows > 0 else { return }
        let grid = HerdrGrid(cols: newCols, rows: newRows)
        // A keyboard or rotation goes through several sizes quickly; only the last matters.
        resizeTask?.cancel()
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, self.mode == .typing, let attachment = self.attachment,
                  // Sizes iOS draws the app at while it's in the background aren't this screen's.
                  // Coming back sends the real one (`appBecameActive`).
                  UIApplication.shared.applicationState == .active else { return }
            self.remember(grid)
            attachment.connection.send(channel: attachment.channel, kind: .resize, payload: grid.frame)
        }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {
        // Reads the position under the terminal's lock, so not from inside its update.
        DispatchQueue.main.async { [weak self] in self?.scrollMoved() }
    }
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func bell(source: TerminalView) {}

    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
        UIApplication.shared.open(url)
    }
}
