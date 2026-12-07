import Foundation
import Testing
@testable import PerlaKit

@Test func terminalFrameRoundTrip() {
    let data = TerminalFrame.encode(id: 0x0102_0304, bytes: [0x61, 0x62])
    let decoded = TerminalFrame.decode(data)
    #expect(decoded?.id == 0x0102_0304)
    #expect(decoded.map { Array($0.payload) } == [0x61, 0x62])
}

@Test func pairingURLRoundTrip() {
    let pairing = Pairing(host: "mac.tail-1.ts.net", port: 7878, token: "abc123")
    #expect(Pairing(url: pairing.url) == pairing)
}

@Test func frameCodingRoundTrip() throws {
    let frame = ClientFrame(id: 7, request: .gitDiff(repo: "~/x", path: "a b.swift", staged: true, untracked: false))
    let decoded = try PDProtocol.decoder.decode(ClientFrame.self, from: PDProtocol.encoder.encode(frame))
    guard case .gitDiff(_, let path, let staged, _) = decoded.request else { Issue.record("wrong case"); return }
    #expect(decoded.id == 7 && path == "a b.swift" && staged)

    let change = GitFileChange(path: "f", index: "?", worktree: "?", conflicted: false)
    let back = try PDProtocol.decoder.decode(GitFileChange.self, from: PDProtocol.encoder.encode(change))
    #expect(back.isUntracked && !back.hasStagedChange)
}


@Test func devicesEncodeViewerAsNull() throws {
    let empty = ConnectedDevices(viewer: nil, phones: [], herdrLinks: [], build: "abc")
    let json = String(decoding: try PDProtocol.encoder.encode(empty), as: UTF8.self)
    #expect(json.contains("\"viewer\":null"))

    let live = ConnectedDevices(viewer: ScreenViewer(name: "sam-iphone", address: "100.64.1.2", since: 1794255752),
                                phones: [ConnectedDevice(name: "sam-iphone", address: "100.64.1.2")], herdrLinks: [], build: "abc")
    #expect(try PDProtocol.decoder.decode(ConnectedDevices.self, from: PDProtocol.encoder.encode(live)) == live)
}

@Test func devicesDecodeFromOlderAgent() throws {
    let old = Data(#"{"phones":["100.64.1.2"],"watchingScreen":true,"herdrLinks":2}"#.utf8)
    let devices = try PDProtocol.decoder.decode(ConnectedDevices.self, from: old)
    #expect(devices.viewer == nil && devices.build == nil && devices.herdrLinks.isEmpty)
    #expect(devices.phones == [ConnectedDevice(name: "100.64.1.2", address: "100.64.1.2")])
}

@Test func newRequestsRoundTrip() throws {
    let frame = ClientFrame(id: 3, request: .permissionRequest(id: "screen"))
    let decoded = try PDProtocol.decoder.decode(ClientFrame.self, from: PDProtocol.encoder.encode(frame))
    guard case .permissionRequest(let id) = decoded.request else { Issue.record("wrong case"); return }
    #expect(id == "screen")
}

@Test func peerAddressesNormalize() {
    #expect(PeerAddress.normalized("100.64.1.2%utun4") == "100.64.1.2")
    #expect(PeerAddress.normalized("::ffff:100.64.1.2") == "100.64.1.2")
    #expect(PeerAddress.normalized("FD7A:115C:A1E0:0:0:0:0:1") == "fd7a:115c:a1e0::1")
    #expect(PeerAddress.isLoopback(PeerAddress.normalized("::ffff:127.0.0.1")))
    #expect(PeerAddress.isLoopback(PeerAddress.normalized("::1")))
    #expect(!PeerAddress.isLoopback("100.127.0.1"))
}

@Test func tailscaleNamesPreferTheDNSLabel() throws {
    let json = Data(#"""
    {"BackendState":"Running",
     "Self":{"HostName":"Sam's Mac","DNSName":"sam-mac.tail-1.ts.net.","TailscaleIPs":["100.64.0.1"]},
     "Peer":{"a":{"HostName":"localhost","DNSName":"sam-iphone.tail-1.ts.net.","TailscaleIPs":["100.64.1.2","FD7A:115C:A1E0::2"]},
             "b":{"HostName":"linux-box","DNSName":"","TailscaleIPs":["100.64.1.3"]},
             "c":{"HostName":"localhost","DNSName":"","TailscaleIPs":["100.64.1.4"]},
             "d":{"HostName":"no-ips","DNSName":"no-ips.tail-1.ts.net.","TailscaleIPs":null}}}
    """#.utf8)
    let status = try #require(TailscaleStatus(json: json))
    #expect(status.connected)
    #expect(status.dnsName == "sam-mac.tail-1.ts.net")
    #expect(status.names["100.64.1.2"] == "sam-iphone")
    #expect(status.names["fd7a:115c:a1e0::2"] == "sam-iphone")
    #expect(status.names["100.64.0.1"] == "sam-mac")
    #expect(status.names["100.64.1.3"] == "linux-box")
    #expect(status.names["100.64.1.4"] == nil)
}

@Test func tailscaleStoppedIsNotConnected() throws {
    let status = try #require(TailscaleStatus(json: Data(#"{"BackendState":"Stopped","Self":{"DNSName":""},"Peer":null}"#.utf8)))
    #expect(!status.connected && status.dnsName == nil && status.names.isEmpty)
}

@Test func identifiesTailnetPairingHosts() {
    for host in ["mac.tailnet.TS.NET.", "mac.tailnet.ts.net", "100.64.0.0", "100.127.255.255",
                 "fd7a:115c:a1e0::1", "::ffff:100.65.1.2"] {
        #expect(PeerAddress.isTailscaleHost(host))
    }
    for host in ["mac.local", "ts.net.example", "localhost", "100.63.255.255", "100.128.0.0",
                 "100.65.999.0", "fd7a:115c:a1e1::1", "192.168.1.1"] {
        #expect(!PeerAddress.isTailscaleHost(host))
    }
}

@Test func timelineGroupsAdjacentToolsAcrossPagesAndKeepsRepliesInOrder() {
    var timeline = SessionTimeline()
    timeline.append([
        ChatItem(id: "one", kind: .toolUse, text: "ls", toolCallID: "a")
    ], provider: .claude)
    timeline.append([
        ChatItem(id: "two", kind: .toolUse, text: "pwd", toolCallID: "b"),
        ChatItem(id: "three", kind: .assistant, text: "I found it."),
        ChatItem(id: "four", kind: .toolResult, text: "error", toolCallID: "a", isError: true),
        ChatItem(id: "five", kind: .toolUse, text: "read")
    ], provider: .claude)
    #expect(timeline.groups.map(\.id) == ["one", "three", "five"])
    #expect(timeline.groups.map(\.range) == [0..<2, 2..<3, 3..<4])
    #expect(timeline.rows[0].result?.isError == true)
}

@Test func workingToolTracksParallelCallsAndResetsForANewUserTurn() {
    var timeline = SessionTimeline()
    let read = ChatItem(id: "read", kind: .toolUse, text: "App.swift", toolName: "Read", toolCallID: "a")
    let shell = ChatItem(id: "shell", kind: .toolUse, text: "swift test", toolName: "Bash", toolCallID: "b")
    timeline.append([read, shell], provider: .claude)
    #expect(timeline.latestTool?.id == shell.id)
    timeline.append([ChatItem(id: "finished", kind: .toolResult, text: "passed", toolCallID: "b")], provider: .claude)
    #expect(timeline.latestTool?.id == read.id)
    timeline.append([ChatItem(id: "next", kind: .user, text: "Again")], provider: .claude)
    timeline.append([ChatItem(id: "late", kind: .toolResult, text: "contents", toolCallID: "a")], provider: .claude)
    #expect(timeline.latestTool == nil)
}
