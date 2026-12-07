import SwiftTerm
import UIKit

/// SwiftTerm's view for Herdr terminals: a tap opens the keyboard, and replies the terminal
/// makes by itself are kept apart from what the person types. Made for reading too: a long press
/// selects text with Copy beside it, without opening the keyboard, and a pinch changes the text size.
final class HerdrTerminalView: TerminalView, UIEditMenuInteractionDelegate {
    private weak var keyboardTap: UITapGestureRecognizer?
    private var editMenu: UIEditMenuInteraction?
    /// The word a long press started on. Dragging on keeps it and takes in everything up to the finger.
    private var anchor: (start: Position, end: Position)?
    /// The tap that put a selection away doesn't also open the keyboard.
    private var tapClearedSelection = false
    private var pinchStart: CGFloat = 0
    private let pinchDelegate = PinchDelegate()
    private var isScrollCheckPending = false
    /// Bytes the emulator answered on its own, such as a focus or cursor report. Not someone typing.
    var onAutomaticReply: (([UInt8]) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    /// The view scrolled, by a finger or by output while it follows the bottom.
    var onScroll: (() -> Void)?
    /// A pinch asks for this text size.
    var onPinch: ((CGFloat) -> Void)?

    func enableTapToType() {
        guard keyboardTap == nil,
              let tap = gestureRecognizers?.compactMap({ $0 as? UITapGestureRecognizer })
                .first(where: { $0.numberOfTapsRequired == 1 && $0.numberOfTouchesRequired == 1 })
        else { return }
        // SwiftTerm's own recognizer, so scrolling and selection keep working.
        tap.addTarget(self, action: #selector(tapped(_:)))
        keyboardTap = tap
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        // After SwiftTerm has handled the tap, whatever order UIKit runs the targets in.
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.tapClearedSelection else { return }
            if !self.isFirstResponder { _ = self.becomeFirstResponder() }
        }
    }

    /// Long press to select and pinch for the text size. SwiftTerm's own long press opens the
    /// keyboard and only offers a Select button, so it's replaced.
    func enableReading() {
        guard editMenu == nil else { return }
        for press in gestureRecognizers ?? [] where press is UILongPressGestureRecognizer { press.isEnabled = false }
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0.4
        addGestureRecognizer(press)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        pinch.delegate = pinchDelegate
        addGestureRecognizer(pinch)
        // One finger scrolls; two are for the text size.
        panGestureRecognizer.maximumNumberOfTouches = 1
        let menu = UIEditMenuInteraction(delegate: self)
        addInteraction(menu)
        editMenu = menu
    }

    // MARK: Selecting

    @objc private func pressed(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: self)
        let snapshot = terminalStateSnapshot()
        let here = position(at: point, in: snapshot)
        switch press.state {
        case .began:
            editMenu?.dismissMenu()
            let word = word(at: here, in: snapshot)
            anchor = word
            setSelectionRange(start: word.start, end: word.end)
            UISelectionFeedbackGenerator().selectionChanged()
        case .changed:
            guard let anchor else { return }
            if Self.isBefore(here, anchor.start) {
                setSelectionRange(start: here, end: anchor.end)
            } else if Self.isBefore(here, anchor.end) {
                setSelectionRange(start: anchor.start, end: anchor.end)
            } else {
                setSelectionRange(start: anchor.start, end: Position(col: here.col + 1, row: here.row))
            }
        case .ended:
            if hasActiveSelection { editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point)) }
        default:
            break
        }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        UIMenu(children: [
            UIAction(title: String(localized: "Copy"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                self?.copySelection()
            },
            UIAction(title: String(localized: "Select All")) { [weak self] _ in
                self?.selectAll()
                // Copy is the next thing anyone wants.
                DispatchQueue.main.async { self?.editMenu?.presentEditMenu(with: configuration) }
            },
        ])
    }

    func copySelection() {
        if let text = getSelection(), !text.isEmpty { UIPasteboard.general.string = text }
        endSelection()
    }

    func endSelection() {
        anchor = nil
        editMenu?.dismissMenu()
        if hasActiveSelection { clearSelection() }
    }

    /// The buffer cell under a point on screen. Rows count from the top of the scrollback.
    private func position(at point: CGPoint, in snapshot: TerminalViewStateSnapshot) -> Position {
        let cell = HerdrCell.size(font.pointSize, scale: window?.screen.scale ?? traitCollection.displayScale)
        let rows = max(snapshot.dimensions.rows, 1), cols = max(snapshot.dimensions.cols, 1)
        let row = Int(((point.y - bounds.minY) / cell.height).rounded(.down))
        let col = Int(((point.x - bounds.minX) / cell.width).rounded(.down))
        return Position(col: min(cols - 1, max(0, col)), row: snapshot.viewportRow + min(rows - 1, max(0, row)))
    }

    /// The word at a cell: a run of anything but blanks and the marks that frame words in a
    /// terminal, so a path or a URL comes whole. On a blank, just that cell.
    private func word(at position: Position, in snapshot: TerminalViewStateSnapshot) -> (start: Position, end: Position) {
        let single = (position, Position(col: position.col + 1, row: position.row))
        guard let line = snapshot.visibleRows.first(where: { $0.row == position.row - snapshot.viewportRow }) else { return single }
        let cells = Self.cells(of: line)
        guard cells.indices.contains(position.col), Self.isWordCell(cells[position.col]) else { return single }
        var start = position.col, end = position.col + 1
        while start > 0, Self.isWordCell(cells[start - 1]) { start -= 1 }
        while end < cells.count, Self.isWordCell(cells[end]) { end += 1 }
        return (Position(col: start, row: position.row), Position(col: end, row: position.row))
    }

    /// One character per cell. The text leaves out the second half of a wide character, which
    /// repeats it here.
    private static func cells(of line: TerminalVisibleRowSnapshot) -> [Character] {
        var characters = Array(line.text)[...]
        var cells: [Character] = []
        for width in line.cellWidths {
            if width == 0, let last = cells.last {
                cells.append(last)
            } else {
                cells.append(characters.popFirst() ?? " ")
            }
        }
        return cells
    }

    private static let wordBreaks = Set("\"'`()[]{}<>|│,;")

    private static func isWordCell(_ character: Character) -> Bool {
        !character.isWhitespace && !wordBreaks.contains(character)
    }

    private static func isBefore(_ a: Position, _ b: Position) -> Bool {
        a.row < b.row || (a.row == b.row && a.col < b.col)
    }

    // MARK: Reading

    /// The rows on screen as plain text, wrapped lines joined back up.
    func visibleText() -> String {
        var lines: [String] = []
        for row in terminalStateSnapshot().visibleRows {
            let text = String(row.text.reversed().drop(while: \.isWhitespace).reversed())
            if row.isWrapped, !lines.isEmpty { lines[lines.count - 1] += text } else { lines.append(text) }
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }

    override var contentOffset: CGPoint {
        didSet {
            guard contentOffset.y != oldValue.y, !isScrollCheckPending else { return }
            // Read once things settle: this runs inside SwiftTerm's own updates, at most once a turn.
            isScrollCheckPending = true
            DispatchQueue.main.async { [weak self] in
                self?.isScrollCheckPending = false
                self?.onScroll?()
            }
        }
    }

    @objc private func pinched(_ pinch: UIPinchGestureRecognizer) {
        switch pinch.state {
        case .began:
            endSelection()
            pinchStart = HerdrFont.size
            // Two fingers rarely land together, so scrolling may have started with the first: stop it.
            panGestureRecognizer.isEnabled = false
            panGestureRecognizer.isEnabled = true
        case .changed:
            onPinch?(pinchStart * pinch.scale)
        default:
            break
        }
    }

    // MARK: SwiftTerm

    nonisolated override func send(source: Terminal, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.onAutomaticReply?(bytes) }
        }
    }

    override func becomeFirstResponder() -> Bool {
        // A tap on a selection puts it away; the next tap opens the keyboard.
        if hasActiveSelection, !isFirstResponder {
            endSelection()
            tapClearedSelection = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.tapClearedSelection = false }
            return false
        }
        let became = super.becomeFirstResponder()
        if became { onFocusChange?(true) }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned { onFocusChange?(false) }
        return resigned
    }
}

/// Lets a pinch start even when another gesture got there first. SwiftTerm adds several of its
/// own (selection and mouse drags, pointer scrolls) besides the scroll view's pan.
private final class PinchDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
