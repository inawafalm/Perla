import AppIntents
import Foundation
import PerlaKit

// The Mac itself: power, sound, what's running, apps and the clipboard.

/// Sends one of the Mac's own actions to the Mac named, the default, or every paired Mac.
@MainActor
private enum MacActions {
    struct Outcome {
        var reached: [String] = []
        var missed: [String] = []

        /// "Locked Studio and MacBook. Couldn't reach Mini."
        func sentence(_ done: String) -> String {
            var text = "\(done) \(reached.spoken)."
            if !missed.isEmpty { text += " Couldn't reach \(missed.spoken)." }
            return text
        }
    }

    static func send(_ action: MacAction, to entity: MacEntity?, all: Bool = false) async throws -> Outcome {
        guard all else {
            let mac = try await IntentMacs.ready(entity)
            try await send(action, to: mac)
            return Outcome(reached: [mac.displayName])
        }
        guard !Fleet.shared.macs.isEmpty else { throw IntentFailure("Pair a Mac in Perla first.") }
        let answering = await IntentMacs.reachable()
        var outcome = Outcome(missed: Fleet.shared.macs.filter { mac in !answering.contains { $0 === mac } }.map(\.displayName))
        for mac in answering {
            do {
                try await send(action, to: mac)
                outcome.reached.append(mac.displayName)
            } catch {
                outcome.missed.append(mac.displayName)
            }
        }
        guard !outcome.reached.isEmpty else { throw IntentFailure("Couldn't reach \(outcome.missed.spoken).") }
        return outcome
    }

    /// The Mac answers an action with its fresh status.
    static func send(_ action: MacAction, to mac: AppModel) async throws {
        if case .status(let status) = try await IntentMacs.ask(mac, .macAction(action)) { mac.status = status }
    }
}

// MARK: - Power

struct LockMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Lock Mac"
    static let description = IntentDescription(
        "Locks a Mac's screen, so it asks for its password again. Whatever is running on it keeps running.",
        categoryName: "Mac", searchKeywords: ["lock screen", "secure"])

    @Parameter(title: "Mac", description: "The Mac to lock. Leave empty for your default Mac.")
    var mac: MacEntity?

    @Parameter(title: "All Macs", description: "Locks every paired Mac instead of one.", default: false)
    var allMacs: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Lock \(\.$mac)") { \.$allMacs }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await MacActions.send(.lock, to: mac, all: allMacs)
        return .result(dialog: "\(outcome.sentence("Locked"))")
    }
}

struct SleepMacDisplayIntent: AppIntent {
    static let title: LocalizedStringResource = "Sleep Mac Display"
    static let description = IntentDescription(
        "Turns a Mac's display off. The Mac itself stays awake and keeps working.",
        categoryName: "Mac", searchKeywords: ["screen off", "display off"])

    @Parameter(title: "Mac", description: "The Mac whose display to turn off. Leave empty for your default Mac.")
    var mac: MacEntity?

    @Parameter(title: "All Macs", description: "Turns off the display of every paired Mac instead of one.", default: false)
    var allMacs: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Sleep the display of \(\.$mac)") { \.$allMacs }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await MacActions.send(.sleepDisplay, to: mac, all: allMacs)
        return .result(dialog: "\(outcome.sentence("Turned off the display of"))")
    }
}

struct SleepMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Sleep Mac"
    static let description = IntentDescription(
        "Puts a Mac to sleep. Agents and commands on it pause, and Perla can't reach it until someone wakes it.",
        categoryName: "Mac", searchKeywords: ["suspend"])

    @Parameter(title: "Mac", description: "The Mac to put to sleep. Leave empty for your default Mac.")
    var mac: MacEntity?

    @Parameter(title: "All Macs", description: "Puts every paired Mac to sleep instead of one.", default: false)
    var allMacs: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Put \(\.$mac) to sleep") { \.$allMacs }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await MacActions.send(.sleep, to: mac, all: allMacs)
        return .result(dialog: "\(outcome.sentence("Put to sleep:"))")
    }
}

struct RestartMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Restart Mac"
    static let description = IntentDescription(
        "Restarts a Mac. Everything running on it ends, including agents and commands, and unsaved work can be lost.",
        categoryName: "Mac", searchKeywords: ["reboot"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Mac", description: "The Mac to restart. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Restart \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        try await requestConfirmation(dialog: "Restart \(mac.displayName)? Everything running on it ends, and unsaved work can be lost.")
        try await MacActions.send(.restart, to: mac)
        return .result(dialog: "\(mac.displayName) is restarting.")
    }
}

struct ShutDownMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Shut Down Mac"
    static let description = IntentDescription(
        "Shuts a Mac down. Everything running on it ends, and Perla can't reach it until someone turns it on again.",
        categoryName: "Mac", searchKeywords: ["power off", "turn off"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Mac", description: "The Mac to shut down. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Shut down \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        try await requestConfirmation(
            dialog: "Shut down \(mac.displayName)? Everything running on it ends, and you can't turn it back on from here.")
        try await MacActions.send(.shutDown, to: mac)
        return .result(dialog: "\(mac.displayName) is shutting down.")
    }
}

struct KeepMacAwakeIntent: AppIntent {
    static let title: LocalizedStringResource = "Keep Mac Awake"
    static let description = IntentDescription(
        "Stops a Mac from going to sleep on its own, so long jobs and agents keep running, or lets it sleep again.",
        categoryName: "Mac", searchKeywords: ["caffeinate", "stay awake", "prevent sleep"])

    @Parameter(title: "Keep Awake", description: "On keeps the Mac awake until you turn this off. Off lets it sleep as usual.",
               default: true)
    var enabled: Bool

    @Parameter(title: "Mac", description: "The Mac to keep awake. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Keep \(\.$mac) awake: \(\.$enabled)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        try await MacActions.send(enabled ? .keepAwakeOn : .keepAwakeOff, to: mac)
        return .result(dialog: enabled ? "\(mac.displayName) will stay awake." : "\(mac.displayName) can sleep again.")
    }
}

// MARK: - Sound

struct SetMacVolumeIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Mac Volume"
    static let description = IntentDescription(
        "Sets how loud a Mac's speakers are. This is the Mac's volume, not this iPhone's.",
        categoryName: "Sound", searchKeywords: ["louder", "quieter", "sound"])

    @Parameter(title: "Volume", description: "A percentage from 0, silent, to 100, full volume.", inclusiveRange: (0, 100))
    var volume: Int

    @Parameter(title: "Mac", description: "The Mac whose volume to set. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Set the volume of \(\.$mac) to \(\.$volume)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        if case .status(let status) = try await IntentMacs.ask(mac, .setVolume(volume)) { mac.status = status }
        return .result(dialog: "\(mac.displayName)'s volume is \(mac.status?.volume ?? volume) percent.")
    }
}

struct MuteMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Mute Mac"
    static let description = IntentDescription(
        "Mutes or unmutes a Mac's speakers. This is the Mac's sound, not this iPhone's.",
        categoryName: "Sound", searchKeywords: ["silence", "unmute", "quiet"])

    @Parameter(title: "Muted", description: "On mutes the Mac. Off turns its sound back on.", default: true)
    var muted: Bool

    @Parameter(title: "Mac", description: "The Mac to mute or unmute. Leave empty for your default Mac.")
    var mac: MacEntity?

    @Parameter(title: "All Macs", description: "Mutes or unmutes every paired Mac instead of one.", default: false)
    var allMacs: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Mute \(\.$mac): \(\.$muted)") { \.$allMacs }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await MacActions.send(muted ? .mute : .unmute, to: mac, all: allMacs)
        return .result(dialog: "\(outcome.sentence(muted ? "Muted" : "Unmuted"))")
    }
}

struct PlayPauseMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Press Play/Pause on Mac"
    static let description = IntentDescription(
        "Presses the play/pause key on a Mac's keyboard from here, which pauses or resumes whatever that Mac is playing. It doesn't choose what plays, and it isn't for audio on this iPhone.",
        categoryName: "Sound", searchKeywords: ["pause", "resume", "music"])

    @Parameter(title: "Mac", description: "The Mac to play or pause on. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Play or pause on \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await MacActions.send(.playPause, to: mac)
        return .result(dialog: "\(outcome.sentence("Pressed play/pause on"))")
    }
}

enum TrackDirection: String, AppEnum {
    case next = "next"
    case previous = "previous"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Track"
    static let caseDisplayRepresentations: [TrackDirection: DisplayRepresentation] = [
        .next: DisplayRepresentation(title: "Next", subtitle: "Skips to the next track"),
        .previous: DisplayRepresentation(title: "Previous", subtitle: "Goes back to the previous track"),
    ]
}

struct SkipTrackOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip Track on Mac"
    static let description = IntentDescription(
        "Presses the Mac's next or previous track key, for whatever is playing on that Mac. Not for music on this iPhone.",
        categoryName: "Sound", searchKeywords: ["next song", "previous song", "skip"])

    @Parameter(title: "Track", description: "Which way to skip.", default: .next)
    var direction: TrackDirection

    @Parameter(title: "Mac", description: "The Mac to skip on. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Skip to the \(\.$direction) track on \(\.$mac)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let outcome = try await MacActions.send(direction == .next ? .nextTrack : .previousTrack, to: mac)
        return .result(dialog: "\(outcome.sentence(direction == .next ? "Skipped ahead on" : "Went back a track on"))")
    }
}

// MARK: - What's going on

struct MacStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Mac Status"
    static let description = IntentDescription(
        "Says how a Mac is doing: its processor, memory and battery, and whether its agents need you.",
        categoryName: "Mac", searchKeywords: ["cpu", "memory", "battery", "how is my Mac"])

    @Parameter(title: "Mac", description: "The Mac to ask about. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Get the status of \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let mac = try await IntentMacs.ready(mac)
        guard case .status(let status) = try await IntentMacs.ask(mac, .status) else { throw IntentMacs.unexpected }
        mac.status = status
        var parts = ["CPU \(Int((status.cpuFraction * 100).rounded()))%", "memory \(Int((status.memoryFraction * 100).rounded()))%"]
        if let battery = status.battery { parts.append("battery \(battery)%\(status.charging == true ? ", charging" : "")") }
        if status.keepAwake == true { parts.append("kept awake") }
        // The agents, when the Mac's terminals are already loaded; this doesn't wait for them.
        let waiting = (mac.herdr.store?.agents.count { $0.attention == .needsYou } ?? 0) + mac.approvals.count
        let working = (mac.herdr.store?.agents.count { $0.attention == .working } ?? 0)
            + mac.claudeSessions.count { $0.state == .working }
        if waiting > 0 {
            parts.append("\(waiting) agent\(waiting == 1 ? " needs" : "s need") you")
        } else if working > 0 {
            parts.append("\(working) agent\(working == 1 ? "" : "s") working")
        }
        let text = "\(mac.displayName): " + parts.joined(separator: ", ") + "."
        return .result(value: text, dialog: "\(text)")
    }
}

struct TopProcessesOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Busiest Processes on Mac"
    static let description = IntentDescription(
        "Says which processes are using the most processor on a Mac right now, for finding what's making it slow or hot.",
        categoryName: "Mac", searchKeywords: ["cpu", "what's using my Mac", "slow", "activity monitor"])

    @Parameter(title: "Mac", description: "The Mac to look at. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Get the busiest processes on \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let mac = try await IntentMacs.ready(mac)
        guard case .processes(let processes) = try await IntentMacs.ask(mac, .processes) else { throw IntentMacs.unexpected }
        let busiest = processes.sorted { $0.cpu > $1.cpu }.prefix(5).filter { $0.cpu >= 1 }
        guard !busiest.isEmpty else {
            let text = "Nothing is using much processor on \(mac.displayName)."
            return .result(value: text, dialog: "\(text)")
        }
        // Percent of one core, as Activity Monitor shows it.
        let text = "On \(mac.displayName): " + busiest.map { "\($0.name) \(Int($0.cpu.rounded()))%" }.joined(separator: ", ") + "."
        return .result(value: text, dialog: "\(text)")
    }
}

struct OpenMacScreenIntent: AppIntent {
    static let title: LocalizedStringResource = "Show Mac Screen"
    static let description = IntentDescription(
        "Shows a Mac's screen live inside Perla on this device, streamed from the Mac, so you can watch and control that Mac from here. Not this iPhone's Home Screen.",
        categoryName: "Mac", searchKeywords: ["screen sharing", "remote desktop", "view screen"])
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "Mac", description: "The Mac whose screen to show. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Show the screen of \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let mac = try IntentMacs.find(mac)
        Fleet.shared.select(mac)
        mac.path = [.mac, .screen]
        return .result()
    }
}

// MARK: - Apps

struct OpenMacAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open App on Mac"
    static let description = IntentDescription(
        "Opens an app on a Mac, or brings it to the front there if it's already open. Not for apps on this iPhone.",
        categoryName: "Apps", searchKeywords: ["launch", "start app"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "App", description: "The app's name as the Mac shows it, such as Xcode or Safari.")
    var app: String

    @Parameter(title: "Mac", description: "The Mac to open it on. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$app) on \(\.$mac)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        guard case .installedApps(let apps) = try await IntentMacs.ask(mac, .installedApps) else { throw IntentMacs.unexpected }
        let found = try await NameMatch.one(app, among: apps, name: { $0.name },
                                            missing: "There's no app called \(app) on \(mac.displayName).") {
            try await $app.requestDisambiguation(among: $0, dialog: "Which app?")
        }
        try await IntentMacs.ask(mac, .appLaunch(path: found.path))
        return .result(dialog: "Opened \(found.name) on \(mac.displayName).")
    }
}

struct QuitMacAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Quit App on Mac"
    static let description = IntentDescription(
        "Quits an app that's open on a Mac. Force quitting ends it at once and loses its unsaved changes.",
        categoryName: "Apps", searchKeywords: ["close app", "force quit", "kill app"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "App", description: "The name of an app that's open on the Mac, such as Xcode or Safari.")
    var app: String

    @Parameter(title: "Force Quit",
               description: "Off asks the app to quit, so it can save first. On ends it at once, for an app that stopped responding.",
               default: false)
    var force: Bool

    @Parameter(title: "Mac", description: "The Mac the app is open on. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Quit \(\.$app) on \(\.$mac)") { \.$force }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        guard case .apps(let apps) = try await IntentMacs.ask(mac, .apps) else { throw IntentMacs.unexpected }
        let found = try await NameMatch.one(app, among: apps, name: { $0.name },
                                            missing: "\(app) isn't open on \(mac.displayName).") {
            try await $app.requestDisambiguation(among: $0, dialog: "Which app?")
        }
        if force {
            try await requestConfirmation(dialog: "Force quit \(found.name) on \(mac.displayName)? Its unsaved changes are lost.")
        }
        try await IntentMacs.ask(mac, .appAction(pid: found.pid, action: force ? .forceQuit : .quit))
        return .result(dialog: force ? "Force quit \(found.name) on \(mac.displayName)." : "Asked \(found.name) to quit on \(mac.displayName).")
    }
}

// MARK: - Clipboard

struct GetMacClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Mac Clipboard"
    static let description = IntentDescription(
        "Returns the text that's on a Mac's clipboard, the last thing copied there.",
        categoryName: "Clipboard", searchKeywords: ["paste", "copied", "pasteboard"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Mac", description: "The Mac whose clipboard to read. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Get the clipboard of \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let mac = try await IntentMacs.ready(mac)
        guard case .clipboard(let clipboard) = try await IntentMacs.ask(mac, .clipboardGet) else { throw IntentMacs.unexpected }
        guard let text = clipboard.text, !text.isEmpty else {
            throw IntentFailure(clipboard.image == nil ? "The clipboard on \(mac.displayName) is empty."
                                                       : "The clipboard on \(mac.displayName) holds an image, not text.")
        }
        return .result(value: text, dialog: "\(text)")
    }
}

struct SetMacClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy to Mac Clipboard"
    static let description = IntentDescription(
        "Puts text on a Mac's clipboard, ready to paste there. It replaces what was on the clipboard.",
        categoryName: "Clipboard", searchKeywords: ["copy", "send text", "pasteboard"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Text", description: "The text to put on the Mac's clipboard.",
               inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    @Parameter(title: "Mac", description: "The Mac whose clipboard to set. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Copy \(\.$text) to the clipboard of \(\.$mac)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        try await IntentMacs.ask(mac, .clipboardSet(Clipboard(text: text, image: nil)))
        return .result(dialog: "Copied to \(mac.displayName)'s clipboard.")
    }
}
