import Foundation
import Observation
import PerlaKit

/// All paired Macs. Each has its own `AppModel` and stays connected so approvals
/// and Claude state arrive from every Mac; the selected one also loads projects,
/// terminals, git and screen.
@MainActor
@Observable
final class Fleet {
    /// The app's one fleet; App Intents and notifications reach it here.
    static let shared = Fleet()

    private(set) var macs: [AppModel] = []
    private(set) var selectedID: String? {
        didSet { UserDefaults.standard.set(selectedID, forKey: "selectedMac") }
    }
    var showsAddMac = false
    /// The Mac whose own screens the Mac part shows. Nil shows the list of Macs.
    /// Herdr's inbox and spaces show every Mac at once, so they don't depend on it.
    var openMacID: String? {
        didSet {
            guard openMacID != oldValue else { return }
            // Leaving a Mac goes back to the top of its screens, so opening it again starts there.
            if let old = macs.first(where: { $0.macID == oldValue }) {
                old.path = []
                old.tab = .mac
            }
            guard let mac = macs.first(where: { $0.macID == openMacID }),
                  mac.macID != selectedID || !mac.isSelected else { return }
            // Switching Macs keeps you where you were: in the Mac's own screens, or in Herdr's.
            mac.showsControls = current?.showsControls ?? false
            current?.isSelected = false
            selectedID = mac.macID
            mac.isSelected = true
        }
    }

    var current: AppModel? { macs.first { $0.macID == selectedID } ?? macs.first }

    /// The Mac you chose for Siri and Shortcuts commands that don't name one. Nil follows the Mac you last opened.
    var defaultMacID: String? {
        didSet { UserDefaults.standard.set(defaultMacID, forKey: "defaultMac") }
    }
    /// Where a command goes when it doesn't name a Mac.
    var defaultMac: AppModel? { macs.first { $0.macID == defaultMacID } ?? current }

    /// A terminal to open in Herdr mode, from a push, the widget or the Live Activity. Herdr mode takes it.
    struct HerdrRequest: Equatable {
        let id = UUID()
        var macID: String?
        /// Nil opens the inbox.
        var address: String?
        /// A bot's chat to open instead.
        var bot: String?
        /// The list of bots to open instead.
        var showsBots = false
    }
    var herdrRequest: HerdrRequest?

    func openHerdr(macID: String?, address: String?) {
        herdrRequest = HerdrRequest(macID: macID, address: address)
    }

    /// Opens the chat with a bot, from its notification or a link, or the list of bots when none is named.
    func openBot(macID: String?, bot: String?) {
        herdrRequest = HerdrRequest(macID: macID, bot: bot, showsBots: bot == nil)
    }

    /// Pending approvals from every Mac, oldest first.
    var allApprovals: [(mac: AppModel, approval: Approval)] {
        macs.flatMap { mac in mac.approvals.map { (mac, $0) } }.sorted { $0.approval.createdAt < $1.approval.createdAt }
    }

    init() {
        let selected = UserDefaults.standard.string(forKey: "selectedMac")
        macs = PairingStore.load().map { AppModel(mac: $0.0, pairing: $0.1) }
        selectedID = macs.contains { $0.macID == selected } ? selected : macs.first?.macID
        let chosen = UserDefaults.standard.string(forKey: "defaultMac")
        defaultMacID = macs.contains { $0.macID == chosen } ? chosen : nil
        current?.isSelected = true
        for mac in macs {
            watch(mac)
            Task { await mac.connect() }
        }
    }

    /// Saves the id a Mac gives itself once it has said, so Siri knows the Mac while it's offline.
    private func watch(_ mac: AppModel) {
        mac.onIdentified = { [weak self] in self?.persist() }
    }

    /// Pairs a new Mac, or updates the token of one already paired at that address.
    func add(_ pairing: Pairing) {
        showsAddMac = false
        if let existing = macs.first(where: { $0.pairing?.host == pairing.host && $0.pairing?.port == pairing.port }) {
            PairingStore.saveToken(pairing.token, for: existing.macID)
            existing.updatePairing(pairing)
            select(existing)
            return
        }
        let saved = SavedMac(id: UUID().uuidString, host: pairing.host, port: pairing.port, name: nil)
        PairingStore.saveToken(pairing.token, for: saved.id)
        let mac = AppModel(mac: saved, pairing: pairing)
        macs.append(mac)
        watch(mac)
        persist()
        select(mac)
        Task { await mac.connect() }
    }

    func remove(_ mac: AppModel) {
        // It stops pushing to this phone first.
        Task {
            await PushRegistrar.shared.forget(mac)
            mac.disconnect()
        }
        HerdrDrafts.shared.forget(macID: mac.macID)
        PairingStore.deleteToken(for: mac.macID)
        macs.removeAll { $0 === mac }
        if defaultMacID == mac.macID { defaultMacID = nil }
        persist()
        if selectedID == mac.macID {
            selectedID = nil
            openMacID = nil
            current?.isSelected = true
        }
    }

    func rename(_ mac: AppModel, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let name = trimmed.isEmpty ? nil : trimmed
        guard name != mac.customName else { return }
        mac.customName = name
        persist()
    }

    /// Opens a Mac. Everything that leads to one, such as a notification, comes through here.
    func select(_ mac: AppModel) {
        openMacID = mac.macID
    }

    func setActive(_ active: Bool) {
        for mac in macs { mac.setActive(active) }
        PushRegistrar.shared.setForeground(active)
        AgentsLive.shared.setNeedsUpdate()
    }

    private func persist() {
        PairingStore.save(macs.compactMap { mac in
            mac.pairing.map { SavedMac(id: mac.macID, host: $0.host, port: $0.port, name: mac.customName, machine: mac.machineID) }
        })
        // The Macs Siri can name are the ones saved here, under these names.
        PerlaDevShortcuts.updateAppShortcutParameters()
    }
}
