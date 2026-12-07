import Foundation
import PerlaKit
import Observation

/// One Mac's Herdr: the connection to its engine, and a terminal for each one on screen.
///
/// There's no second pairing. The Perla agent passes this connection to the engine
/// on the port two above its own, checking the same token.
@MainActor
@Observable
final class HerdrLink {
    private(set) var store: HerdrStore?
    @ObservationIgnored private var surfaces: [String: HerdrSurface] = [:]
    @ObservationIgnored private var pairing: Pairing?

    func connect(_ pairing: Pairing, macID: String) {
        guard pairing != self.pairing else { return store?.resume() ?? () }
        stop()
        self.pairing = pairing
        let (host, port, token) = (pairing.host, pairing.port + 2, pairing.token)
        let store = HerdrStore(clientID: macID) { RelayTransport(host: host, port: port, token: token) }
        self.store = store
        store.connect()
    }

    func stop() {
        store?.disconnect()
        store = nil
        surfaces = [:]
        pairing = nil
    }

    func resume() { store?.resume() }

    /// Coming back in starts from what's most urgent.
    func clearSelection() { store?.selection = nil }

    /// A terminal's screen. It lives here so SwiftUI can rebuild layouts without losing it.
    func surface(for address: String) -> HerdrSurface? {
        guard let store else { return nil }
        if let surface = surfaces[address] { return surface }
        let surface = HerdrSurface(address: address, store: store)
        surfaces[address] = surface
        // Ones that have ended have nothing left to keep.
        surfaces = surfaces.filter { store.terminals[$0.key]?.isLive == true || $0.key == address }
        return surface
    }
}
