import AppIntentsTesting
import XCTest

/// Runs the Siri and Shortcuts commands the way Siri runs them, in the installed app, against a
/// private Perla agent and Herdr engine. Skipped without them:
///
///     ONLY_CLASS=SiriIntentTests Scripts/test-herdr-mode.sh
///
/// The private agent still runs on this Mac, so only commands that are harmless here are run:
/// nothing locks it, changes its volume, or touches its clipboard or apps.
final class SiriIntentTests: XCTestCase {
    private let perla = IntentDefinitions(bundleIdentifier: "com.example.perla")
    private var macs: AppEntityDefinition { perla.entities["MacEntity"] }
    private var projects: AppEntityDefinition { perla.entities["ProjectEntity"] }
    private var agents: AppEntityDefinition { perla.entities["AgentEntity"] }

    override func setUp() async throws {
        continueAfterFailure = false
        guard let pairURL = ProcessInfo.processInfo.environment["PERLA_TEST_PAIR_URL"] else {
            throw XCTSkip("Run with ONLY_CLASS=SiriIntentTests Scripts/test-herdr-mode.sh")
        }
        await MainActor.run {
            let app = XCUIApplication()
            app.launchArguments = ["-perla.didChooseAppLayout", "YES", "-pairURL", pairURL]
            app.launch()
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
            if allow.waitForExistence(timeout: 3) { allow.tap() }
        }
        // Paired and answering before anything is asked of it.
        for _ in 0..<60 {
            if try await macs.allEntities().contains(where: reachable) { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("The app never reached the private agent")
    }

    private func reachable(_ mac: AnyAppEntity) -> Bool { (try? mac.isReachable) == true }

    /// The private agent's Mac. A simulator can still hold Macs paired by earlier runs, which don't answer;
    /// they stand in for a second Mac that's offline.
    private func theMac() async throws -> AnyAppEntity {
        let all = try await macs.allEntities()
        return try XCTUnwrap(all.first(where: reachable), "The paired Mac should be something Siri can name")
    }

    private func sampleProject() async throws -> AnyAppEntity {
        let found = try await projects.entities(matching: "sample-app")
        return try XCTUnwrap(found.first, "The Mac's project should be found by name")
    }

    /// The agent in the demo space, which asks "Do you want to proceed? 1. Yes 2. No" and waits.
    private func waitingAgent() async throws -> AnyAppEntity {
        for _ in 0..<20 {
            for agent in try await agents.allEntities() {
                let name: String = try agent.name
                let status: AnyAppEnum = try agent.status
                if name == "demo", status.rawValue == "needsYou" { return agent }
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        throw XCTSkip("The demo space's waiting agent isn't there")
    }

    func testTheMacIsKnownByItsOwnIdAndIsTheDefault() async throws {
        let mac = try await theMac()
        let name: String = try mac.name
        XCTAssertFalse(name.isEmpty)
        let isDefault: Bool = try mac.isDefault
        XCTAssertTrue(isDefault, "The Mac opened last is where commands go until another is chosen")
        let defaults = try await macs.allEntities().filter { (try? $0.isDefault) == true }
        XCTAssertEqual(defaults.count, 1, "Only one Mac is the default")
        // The id the Mac gives itself, not this pairing's, so another device knows it as the same Mac.
        let id = mac.identifier.instanceIdentifier
        XCTAssertNotNil(id.range(of: "^[0-9a-f]{32}$", options: .regularExpression), "Unexpected Mac id: \(id)")
        let named = try await macs.entities(matching: name)
        XCTAssertEqual(named.count, 1, "Saying the Mac's name should find it")
    }

    func testStatusGoesToTheDefaultMacOrTheOneNamed() async throws {
        let status: String = try await perla.intents["MacStatusIntent"].makeIntent().run().value
        XCTAssertTrue(status.contains("CPU"), status)
        let named: String = try await perla.intents["MacStatusIntent"].makeIntent(mac: try await theMac()).run().value
        XCTAssertTrue(named.contains("memory"), named)
        let busiest: String = try await perla.intents["TopProcessesOnMacIntent"].makeIntent().run().value
        XCTAssertFalse(busiest.isEmpty)
    }

    func testAProjectKnowsItsMacAndItsGitStatus() async throws {
        let project = try await sampleProject()
        let path: String = try project.path
        XCTAssertTrue(path.hasSuffix("/Projects/sample-app"), path)
        let macID = try await theMac().identifier.instanceIdentifier
        XCTAssertEqual(project.identifier.instanceIdentifier, "\(macID):\(path)")
        // A shortcut saved before projects knew their Mac holds the bare path. It still finds the project.
        let saved = try await projects.entities(identifiers: [path])
        XCTAssertEqual(saved.count, 1, "An id from before should still find its project")

        let status: String = try await perla.intents["GitStatusIntent"].makeIntent(project: project).run().value
        XCTAssertTrue(status.hasPrefix("sample-app is on "), status)
    }

    func testACommandRunsInItsProjectOnTheMac() async throws {
        // The script that started this looks for the file afterwards.
        try await perla.intents["RunCommandOnMacIntent"]
            .makeIntent(command: "touch siri-ran", project: try await sampleProject(), notify: false).run()
    }

    func testAgentsAreListedAndAWaitingOneIsAnswered() async throws {
        let agent = try await waitingAgent()
        try await perla.intents["AgentsStatusIntent"].makeIntent().run()

        // It's asking something, so a message would land in its question. It has to be answered first.
        do {
            try await perla.intents["MessageAgentIntent"].makeIntent(agent: agent, message: "hello").run()
            XCTFail("An agent that's asking something shouldn't take a message")
        } catch {}

        // "Deny" is its "2. No". The script that started this checks the key reached the agent.
        try await perla.intents["AnswerAgentIntent"]
            .makeIntent(answer: perla.enums["AgentAnswer"].makeCase("deny"), agent: agent).run()
    }
}
