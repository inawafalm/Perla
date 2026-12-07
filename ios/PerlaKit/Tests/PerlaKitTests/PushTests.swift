import CryptoKit
import Foundation
import Testing
@testable import PerlaKit

private func agent(_ address: String, _ state: String?, turn: Int = 0, seen: Int? = nil, task: String? = nil,
                   parent: String? = nil, live: Bool = true, since: Double = 0, msg: String? = nil) -> HerdrTerminal {
    var status: JSON = .null
    if let state {
        var record: [String: JSON] = ["state": .string(state), "app": "claude-code"]
        if let task { record["title"] = .string(task) }
        if let msg { record["msg"] = .string(msg) }
        status = .object(record)
    }
    var record: [String: JSON] = ["address": .string(address), "cwd": "/tmp", "turn": .number(Double(turn)), "status": status,
                                  "state": .string(live ? "live" : "finished"), "status_ms": .number(since * 1000)]
    if let seen { record["labels"] = ["herdr.seen": .string(String(seen))] }
    if let parent { record["parent"] = .string(parent) }
    return HerdrTerminal(record: .object(record))
}

private func byAddress(_ terminals: [HerdrTerminal]) -> [String: HerdrTerminal] {
    Dictionary(uniqueKeysWithValues: terminals.map { ($0.address, $0) })
}

private let layout = HerdrLayout(document: ["spaces": [[
    "id": "s", "name": "api", "folder": "/src/api",
    "tabs": [["id": "t", "name": "", "root": ["id": "t", "type": "row", "children": [
        ["id": "p1", "type": "block", "content": ["terminal": "t1"]],
        ["id": "p2", "type": "block", "content": ["terminal": "t2"]],
    ]]]],
]]])

@Suite struct AlertRuleTests {
    @Test func onlyChangesCount() {
        let before = AgentAlerts.marks(byAddress([agent("t1", "working", turn: 1, seen: 1)]))
        // A new agent that's already waiting, and one that keeps waiting, stay quiet.
        let after = AgentAlerts.marks(byAddress([agent("t1", "working", turn: 1, seen: 1), agent("t2", "blocked")]))
        #expect(AgentAlerts.changes(from: before, to: after).isEmpty)
        #expect(AgentAlerts.changes(from: after, to: after).isEmpty)
    }

    @Test func turningToNeedsYouAlerts() {
        let before = AgentAlerts.marks(byAddress([agent("t1", "working", turn: 1, seen: 1)]))
        let after = AgentAlerts.marks(byAddress([agent("t1", "blocked", turn: 1, seen: 1)]))
        #expect(AgentAlerts.changes(from: before, to: after) == [AgentAlert(address: "t1", kind: .needsYou)])
        // An error needs you too.
        let failed = AgentAlerts.marks(byAddress([agent("t1", "error", turn: 1, seen: 1)]))
        #expect(AgentAlerts.changes(from: before, to: failed).map(\.kind) == [.needsYou])
    }

    @Test func aNewFinishedTurnAlertsOnce() {
        let before = AgentAlerts.marks(byAddress([agent("t1", "working", turn: 1, seen: 1)]))
        let finished = AgentAlerts.marks(byAddress([agent("t1", "idle", turn: 2, seen: 1)]))
        #expect(AgentAlerts.changes(from: before, to: finished) == [AgentAlert(address: "t1", kind: .done)])
        // Seen on the Mac as it finished: idle, nothing to say.
        let watched = AgentAlerts.marks(byAddress([agent("t1", "idle", turn: 2, seen: 2)]))
        #expect(AgentAlerts.changes(from: before, to: watched).isEmpty)
        // Still done, same turn: already said.
        #expect(AgentAlerts.changes(from: finished, to: finished).isEmpty)
    }

    @Test func aMomentLaterItMustStillHold() {
        let alert = AgentAlert(address: "t1", kind: .needsYou)
        #expect(AgentAlerts.holds(alert, for: agent("t1", "blocked")))
        #expect(!AgentAlerts.holds(alert, for: agent("t1", "working")))
        #expect(!AgentAlerts.holds(alert, for: nil))
        let done = AgentAlert(address: "t1", kind: .done)
        #expect(AgentAlerts.holds(done, for: agent("t1", "idle", turn: 2, seen: 1)))
        #expect(!AgentAlerts.holds(done, for: agent("t1", "idle", turn: 2, seen: 2)))
        #expect(!AgentAlerts.holds(done, for: agent("t1", "idle", turn: 2, seen: 1, live: false)))
    }

    @Test func saysSpaceTaskAndWhat() {
        let waiting = agent("t1", "blocked", task: "Fix the flaky test", msg: "Allow Bash?")
        let text = AgentAlerts.text(for: AgentAlert(address: "t1", kind: .needsYou), terminal: waiting, layout: layout)
        #expect(text.title == "api · Fix the flaky test needs you")
        #expect(text.body == "Allow Bash?")
        let done = AgentAlerts.text(for: AgentAlert(address: "t1", kind: .done), terminal: agent("t1", "idle", task: "api"), layout: layout)
        #expect(done.title == "api is done" && done.body == nil)
        // Not in a space: its own name.
        let loose = AgentAlerts.text(for: AgentAlert(address: "t9", kind: .done), terminal: agent("t9", "done"), layout: layout)
        #expect(loose.title == "Claude Code is done")
    }
}

@Suite struct AgentBoardTests {
    @Test func countsAndOrdersLikeTheInbox() {
        let board = AgentBoard(terminals: byAddress([
            agent("t1", "working", turn: 1, seen: 1, task: "Refactor", since: 100),
            agent("t2", "blocked", task: "Migrate", since: 50),
            agent("t3", "idle", turn: 3, seen: 2, since: 200),
            agent("t4", "idle", turn: 3, seen: 3),
            agent("t5", "working", parent: "t1"),
            agent("t6", "blocked", parent: "t1", since: 10),
            agent("t7", "working", live: false),
        ]), layout: layout)
        #expect((board.needsYou, board.working, board.done) == (2, 1, 1))
        #expect(board.agents.map(\.id) == ["t2", "t6", "t3", "t1"])
        #expect(board.agents.first?.space == "api" && board.agents.first?.task == "Migrate")
        #expect(board.agents.first?.app == "Claude Code")
        #expect(board.isActive)
        #expect(AgentBoard(terminals: [:], layout: layout).isEmpty)
    }

    @Test func keepsToTheLimitAndClipsLongText() {
        let many = (1...9).map { agent("t\($0)", "working", task: String(repeating: "x", count: 200)) }
        let board = AgentBoard(terminals: byAddress(many), layout: HerdrLayout())
        #expect(board.working == 9 && board.agents.count == AgentBoard.limit)
        #expect(board.agents.allSatisfy { $0.task.count == 60 })
    }

    @Test func aRosterListsMoreAndCutsBackToWhatAnActivityCarries() {
        let many = (1...9).map { agent("t\($0)", "working", task: "Task \($0)", since: Double($0)) }
        let roster = AgentBoard(terminals: byAddress(many), layout: layout, limit: AgentBoard.rosterLimit)
        #expect(roster.agents.count == 9)
        // The first few of the list are the ones the smaller board would have picked.
        #expect(roster.listing() == AgentBoard(terminals: byAddress(many), layout: layout))
        #expect(roster.listing().working == 9)
    }

    @Test func fitsInALiveActivityPush() throws {
        let many = (1...9).map { agent("t\($0)", "blocked", task: String(repeating: "é", count: 200), since: 1) }
        let board = AgentBoard(terminals: byAddress(many), layout: layout)
        let payload = try APNs.activity(.start, state: board, timestamp: .now, staleDate: .now, attributesType: "AgentsActivityAttributes",
                                        attributes: ["macID": UUID().uuidString, "macName": String(repeating: "m", count: 60)],
                                        alert: ("Perla", "9 agents need you"))
        #expect(payload.count < 4096)
    }
}

@Suite struct APNsTests {
    static let key = P256.Signing.PrivateKey()
    static let credentials = try! APNs.Credentials(pem: key.pemRepresentation, keyID: "ABC123DEFG", teamID: "TEAM123456")

    private func decode(_ part: Substring) throws -> [String: Any] {
        var text = part.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while text.count % 4 != 0 { text += "=" }
        let data = try #require(Data(base64Encoded: text))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func providerTokenIsASignedES256JWT() throws {
        let token = try APNs.token(Self.credentials, issuedAt: Date(timeIntervalSince1970: 1_700_000_000))
        let parts = token.split(separator: ".")
        try #require(parts.count == 3)
        #expect(!token.contains("=") && !token.contains("+") && !token.contains("/"))
        let header = try decode(parts[0]), claims = try decode(parts[1])
        #expect(header["alg"] as? String == "ES256" && header["kid"] as? String == "ABC123DEFG")
        #expect(claims["iss"] as? String == "TEAM123456" && claims["iat"] as? Int == 1_700_000_000)
        var signature = parts[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while signature.count % 4 != 0 { signature += "=" }
        let raw = try #require(Data(base64Encoded: signature))
        #expect(raw.count == 64)
        let ecdsa = try P256.Signing.ECDSASignature(rawRepresentation: raw)
        #expect(Self.key.publicKey.isValidSignature(ecdsa, for: Data("\(parts[0]).\(parts[1])".utf8)))
    }

    @Test func aWrongKeyFileIsRefused() {
        #expect(throws: (any Error).self) { try APNs.Credentials(pem: "not a key", keyID: "K", teamID: "T") }
    }

    @Test func alertRequestHeaders() throws {
        let push = APNs.Push(type: .alert, deviceToken: "abcd", environment: .sandbox,
                             payload: APNs.alert(title: "t", body: nil, thread: nil, timeSensitive: false), priority: 10, collapseID: "t1")
        let request = push.request(token: "jwt")
        #expect(request.url?.absoluteString == "https://api.sandbox.push.apple.com/3/device/abcd")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "authorization") == "bearer jwt")
        #expect(request.value(forHTTPHeaderField: "apns-topic") == "com.example.perla")
        #expect(request.value(forHTTPHeaderField: "apns-push-type") == "alert")
        #expect(request.value(forHTTPHeaderField: "apns-priority") == "10")
        #expect(request.value(forHTTPHeaderField: "apns-collapse-id") == "t1")
        #expect(request.value(forHTTPHeaderField: "apns-expiration") == "0")
    }

    @Test func liveActivityAndWidgetTopics() {
        let activity = APNs.Push(type: .liveactivity, deviceToken: "ff", environment: .production, payload: Data()).request(token: "j")
        #expect(activity.url?.host == "api.push.apple.com")
        #expect(activity.value(forHTTPHeaderField: "apns-topic") == "com.example.perla.push-type.liveactivity")
        #expect(activity.value(forHTTPHeaderField: "apns-push-type") == "liveactivity")
        #expect(activity.value(forHTTPHeaderField: "apns-priority") == nil)
        let widget = APNs.Push(type: .widgets, deviceToken: "ff", environment: .production, payload: APNs.widgetsChanged()).request(token: "j")
        #expect(widget.value(forHTTPHeaderField: "apns-topic") == "com.example.perla.push-type.widgets")
        #expect(String(decoding: widget.httpBody ?? Data(), as: UTF8.self) == #"{"aps":{"content-changed":true}}"#)
    }

    @Test func alertPayload() throws {
        let data = APNs.alert(title: "api · Fix it needs you", body: "Allow Bash?", thread: "t1", timeSensitive: true,
                              info: ["mac": "M", "terminal": "t1", "aps": "ignored"])
        #expect(String(decoding: data, as: UTF8.self) ==
            #"{"aps":{"alert":{"body":"Allow Bash?","title":"api · Fix it needs you"},"interruption-level":"time-sensitive","sound":"default","thread-id":"t1"},"mac":"M","terminal":"t1"}"#)
        let quiet = APNs.alert(title: "api is done", body: nil, thread: nil, timeSensitive: false)
        #expect(String(decoding: quiet, as: UTF8.self) == #"{"aps":{"alert":{"title":"api is done"},"sound":"default"}}"#)
    }

    @Test func liveActivityPayloadCarriesTheBoardAsActivityKitReadsIt() throws {
        let board = AgentBoard(needsYou: 1, working: 2, done: 0, agents: [
            .init(id: "t1", space: "api", task: "Fix", app: "Codex", status: .needsYou, since: Date(timeIntervalSinceReferenceDate: 1000)),
        ])
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let update = try APNs.activity(.update, state: board, timestamp: now, staleDate: now.addingTimeInterval(60), relevance: 50)
        let aps = try #require((try JSONSerialization.jsonObject(with: update) as? [String: Any])?["aps"] as? [String: Any])
        #expect(aps["event"] as? String == "update" && aps["timestamp"] as? Int == 1_700_000_000)
        #expect(aps["stale-date"] as? Int == 1_700_000_060 && aps["relevance-score"] as? Double == 50)
        #expect(aps["attributes-type"] == nil && aps["alert"] == nil)
        let state = try JSONSerialization.data(withJSONObject: try #require(aps["content-state"]))
        #expect(try JSONDecoder().decode(AgentBoard.self, from: state) == board)

        let start = try APNs.activity(.start, state: board, timestamp: now, attributesType: "AgentsActivityAttributes",
                                      attributes: ["macID": "M", "macName": "Studio"], alert: ("Perla", "1 needs you"))
        let started = try #require((try JSONSerialization.jsonObject(with: start) as? [String: Any])?["aps"] as? [String: Any])
        #expect(started["event"] as? String == "start")
        #expect(started["attributes-type"] as? String == "AgentsActivityAttributes")
        #expect((started["attributes"] as? [String: String]) == ["macID": "M", "macName": "Studio"])
        #expect((started["alert"] as? [String: String]) == ["title": "Perla", "body": "1 needs you"])

        let end = try APNs.activity(.end, state: board, timestamp: now, dismissalDate: now)
        let ended = try #require((try JSONSerialization.jsonObject(with: end) as? [String: Any])?["aps"] as? [String: Any])
        #expect(ended["event"] as? String == "end" && ended["dismissal-date"] as? Int == 1_700_000_000)
    }

    @Test func outcomes() {
        #expect(APNs.Outcome(status: 200, body: Data()) == .sent)
        #expect(APNs.Outcome(status: 410, body: Data(#"{"reason":"Unregistered"}"#.utf8)) == .badToken)
        #expect(APNs.Outcome(status: 400, body: Data(#"{"reason":"BadDeviceToken"}"#.utf8)) == .badToken)
        #expect(APNs.Outcome(status: 403, body: Data(#"{"reason":"ExpiredProviderToken"}"#.utf8)) == .badProviderToken)
        #expect(APNs.Outcome(status: 429, body: Data(#"{"reason":"TooManyRequests"}"#.utf8)) == .failed("429 TooManyRequests"))
    }

    @Test func registrationsTravelOverTheProtocol() throws {
        let registration = PushRegistration(device: "D", name: "iPhone", macID: "M", environment: .sandbox, alertToken: "aa")
        let frame = ClientFrame(id: 3, request: .pushRegister(registration))
        let decoded = try PDProtocol.decoder.decode(ClientFrame.self, from: PDProtocol.encoder.encode(frame))
        guard case .pushRegister(let back) = decoded.request else { Issue.record("wrong request"); return }
        #expect(back == registration)
        #expect(Data([0x0f, 0xa0]).hexString == "0fa0")
    }
}
