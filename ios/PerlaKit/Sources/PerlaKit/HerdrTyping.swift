import Foundation

extension HerdrStore {
    /// Presses keys in a terminal now, the way the terminal screen types: as the active viewer, on the
    /// terminal's stream. `press` and `compose` wait for ~3 s of quiet first, too slow for answering a
    /// question. Joins at the terminal's current size, so nobody's screen changes size.
    public func type(_ bytes: [UInt8], into address: String) async throws {
        try await type(presses: [bytes], into: address)
    }

    /// Presses keys one after another, such as arrows to a choice and then Return. A program reads keys
    /// that arrive together as one, and an arrow and a Return in one read move without choosing.
    public func type(presses: [[UInt8]], into address: String) async throws {
        guard let terminal = terminals[address], terminal.isLive else { throw HerdrError("That terminal has ended.") }
        // `resumed`: takes the size only once it types, and it's the size the terminal already has.
        let attachment = try await attach(address, cols: terminal.cols, rows: terminal.rows, observe: false, history: 0, resumed: true) { _, _ in }
        for (index, press) in presses.enumerated() {
            if index > 0 { try? await Task.sleep(for: .milliseconds(60)) }
            attachment.connection.send(channel: attachment.channel, kind: .data, payload: Data(press))
        }
        // Frames go out in order, so the keys reach the engine before the stream ends.
        attachment.connection.close(channel: attachment.channel)
    }
}
