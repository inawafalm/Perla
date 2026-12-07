import AppIntents
import Foundation
import PerlaKit

// What a Mac is serving on localhost: see it, open it here, stop it.

struct DevServersOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Dev Servers on Mac"
    static let description = IntentDescription(
        "Says what is listening on a network port on a Mac, such as a web app running on localhost 3000, with each one's program, port and the folder it was started in.",
        categoryName: "Dev Servers", searchKeywords: ["localhost", "what's running", "port", "web server", "listening"],
        resultValueName: "Dev Servers")

    @Parameter(title: "Mac", description: "The Mac to look at. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Get the dev servers on \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let mac = try await IntentMacs.ready(mac)
        let servers = try await DevServerLookup.all(on: mac)
        let text = servers.isEmpty ? "Nothing is listening on \(mac.displayName)."
                                   : "On \(mac.displayName): \(servers.map(\.spoken).spoken)."
        return .result(value: text, dialog: "\(text)")
    }
}

struct OpenDevServerIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Dev Server from Mac"
    static let description = IntentDescription(
        "Shows on this device what a Mac is serving on one of its own ports, such as a web app on the Mac's localhost 3000, by routing it through the Mac into Perla. It takes a port number on the Mac, not a web address, and isn't for websites on the internet.",
        categoryName: "Dev Servers", searchKeywords: ["localhost", "preview", "view the site", "test the app", "browser"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var supportedModes: IntentModes { .foreground }

    @Parameter(title: "Port", description: "The port the server listens on, such as 3000.", inclusiveRange: (1, 65535))
    var port: Int

    @Parameter(title: "Mac", description: "The Mac that's serving it. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary { Summary("Open port \(\.$port) from \(\.$mac)") }

    @MainActor
    func perform() async throws -> some IntentResult {
        let mac = try await IntentMacs.ready(mac)
        guard try await DevServerLookup.all(on: mac).contains(where: { $0.port == port }) else {
            throw IntentFailure("Nothing is listening on port \(port) on \(mac.displayName).")
        }
        // The Mac passes this phone's connections on, so a server that only listens on localhost opens too.
        guard case .forward(let host, let forwarded) = try await IntentMacs.ask(mac, .portForward(port: port)) else {
            throw IntentMacs.unexpected
        }
        Fleet.shared.select(mac)
        mac.path = [.ports, .web("http://\(host):\(forwarded)/")]
        return .result()
    }
}

struct StopDevServerIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Dev Server on Mac"
    static let description = IntentDescription(
        "Ends the program that's listening on a port on a Mac, such as a dev server stuck on localhost 3000. What it was serving stops until someone starts it again.",
        categoryName: "Dev Servers", searchKeywords: ["kill", "localhost", "free the port", "port in use", "shut down server"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Port", description: "The port the server listens on, such as 3000.", inclusiveRange: (1, 65535))
    var port: Int

    @Parameter(title: "Force Stop",
               description: "Off asks the program to stop, so it can clean up. On ends it at once, for one that didn't stop when asked.",
               default: false)
    var force: Bool

    @Parameter(title: "Mac", description: "The Mac the server runs on. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Stop the server on port \(\.$port) on \(\.$mac)") { \.$force }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mac = try await IntentMacs.ready(mac)
        guard let server = try await DevServerLookup.all(on: mac).first(where: { $0.port == port }) else {
            throw IntentFailure("Nothing is listening on port \(port) on \(mac.displayName).")
        }
        try await requestConfirmation(dialog: "Stop \(server.spoken) on \(mac.displayName)?")
        try await IntentMacs.ask(mac, .processKill(pid: server.listener.pid, force: force))
        return .result(dialog: "Stopped \(server.spoken).")
    }
}

@MainActor
private enum DevServerLookup {
    /// What's listening on a Mac, with a reason Siri can say when the Mac can't tell.
    static func all(on mac: AppModel) async throws -> [DevServer] {
        do {
            return try await mac.devServers()
        } catch let failure as AgentFailure {
            throw IntentFailure(failure.message)
        } catch {
            throw IntentFailure(AgentConnection.explain(error, host: mac.displayName))
        }
    }
}
