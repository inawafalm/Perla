import Foundation
import Observation
import PerlaKit
import SwiftTerm
import UIKit

/// The phone side of one agent terminal (shell, herdr or Claude). The
/// `TerminalView` is owned here, not by SwiftUI, so scrollback survives tab
/// switches and fold/unfold relayouts.
@MainActor
@Observable
final class TerminalSession: NSObject {
    /// The agent terminal id.
    let name: String
    var title: String
    private(set) var isAttached = false
    private(set) var ended = false
    var fontSize: CGFloat = 13 {
        didSet { view.font = Self.font(fontSize) }
    }

    @ObservationIgnored let view: TerminalView
    @ObservationIgnored private(set) var terminalID: UInt32?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var cols = 80
    @ObservationIgnored private var rows = 24
    /// Whether to re-attach after a reconnect.
    @ObservationIgnored private(set) var wantsAttachment = false

    init(name: String, title: String, model: AppModel) {
        self.name = name
        self.title = title
        self.model = model
        view = TerminalView(frame: CGRect(x: 0, y: 0, width: 400, height: 600), font: Self.font(13))
        super.init()
        view.terminalDelegate = self
        view.nativeBackgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)
        view.nativeForegroundColor = UIColor(white: 0.92, alpha: 1)
        view.optionAsMetaKey = true
        // Swipe down on the terminal to put the keyboard away.
        view.keyboardDismissMode = .interactive
    }

    /// Shows or hides the keyboard for this terminal.
    func toggleKeyboard() {
        if view.isFirstResponder { _ = view.resignFirstResponder() } else { _ = view.becomeFirstResponder() }
    }

    private static func font(_ size: CGFloat) -> UIFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    func attach() async {
        guard let model, terminalID == nil else { return }
        wantsAttachment = true
        ended = false
        do {
            let response = try await model.connection.request(.terminalAttach(id: name, cols: cols, rows: rows))
            guard case .terminal(let id) = response else { return }
            terminalID = id
            isAttached = true
            model.register(self, id: id)
        } catch {
            model.show(error)
        }
    }

    /// Detaches this phone; the terminal keeps running on the Mac.
    func detach() {
        wantsAttachment = false
        if let id = terminalID { model?.connection.notify(.terminalDetach(terminal: id)) }
    }

    func receive(_ data: Data) {
        view.feed(byteArray: ArraySlice(data))
    }

    /// Called when the terminal exited on the Mac, or the connection dropped.
    func connectionLost(sessionEnded: Bool) {
        terminalID = nil
        isAttached = false
        if sessionEnded && wantsAttachment { ended = true }
    }
}

extension TerminalSession: @preconcurrency TerminalViewDelegate {
    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard let id = terminalID else { return }
        model?.connection.sendTerminal(id: id, bytes: data)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 0, newRows > 0, newCols != cols || newRows != rows else { return }
        cols = newCols
        rows = newRows
        if let id = terminalID { model?.connection.notify(.terminalResize(terminal: id, cols: newCols, rows: newRows)) }
    }

    func setTerminalTitle(source: TerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func scrolled(source: TerminalView, position: Double) {}

    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link) { UIApplication.shared.open(url) }
    }

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}

    func clipboardCopy(source: TerminalView, content: Data) {
        if let text = String(data: content, encoding: .utf8) { UIPasteboard.general.string = text }
    }
}
