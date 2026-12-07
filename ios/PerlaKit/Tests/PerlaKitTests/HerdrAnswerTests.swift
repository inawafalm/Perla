import Foundation
import Testing
@testable import PerlaKit

/// Reading an agent's question off its screen, with screens as Claude Code and Codex draw them.
@Suite struct PromptTests {
    static let claudeBash = """
    ⏺ Here's the plan:
      1. Reproduce the flaky retry test
      2. Fix the backoff

    ⏺ Bash(npm test -- --runInBand)
      ⎿  Running…

    ────────────────────────────────────────────────────────────────────────────────
     Bash command

       npm test -- --runInBand
       Run the test suite serially

     Do you want to proceed?
     ❯ 1. Yes
       2. Yes, and don't ask again for npm test commands in /Users/me/Desktop/hiking
       3. No, and tell Claude what to do differently (esc)

     Esc to cancel · Tab to add additional instructions



    """

    @Test func claudeCodePermission() throws {
        let prompt = try #require(HerdrPrompt.parse(Self.claudeBash))
        #expect(prompt.question == "Do you want to proceed?")
        #expect(prompt.choices.map(\.key) == ["1", "2", "3"])
        #expect(prompt.choices[0].title == "Yes")
        #expect(prompt.choices[1].title == "Yes, and don't ask again for npm test commands in /Users/me/Desktop/hiking")
        #expect(prompt.choices[2].shortTitle == "No, and tell Claude what to do differently")
        #expect(prompt.choices[1].bytes == [0x32])
        // What it's about: the box's own lines, not the transcript above the line that boxes it in.
        #expect(prompt.context == "Bash command\n\n  npm test -- --runInBand\n  Run the test suite serially")
    }

    @Test func claudeCodeEditStopsAtTheDiff() throws {
        let screen = """
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         Edit file
         src/retry.ts
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
          12  -  const attempts = 3
          12  +  const attempts = 5
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         Do you want to make this edit to retry.ts?
         ❯ 1. Yes
           2. Yes, allow all edits during this session (shift+tab)
           3. No, and tell Claude what to do differently (esc)

         Esc to cancel
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.question == "Do you want to make this edit to retry.ts?")
        #expect(prompt.choices.count == 3)
        // Only a one-key hint goes; "(shift+tab)" stays, it isn't one key.
        #expect(prompt.choices[1].shortTitle == "Yes, allow all edits during this session (shift+tab)")
        // The file and its changes, without the dashed dividers between them.
        #expect(prompt.context == "Edit file\nsrc/retry.ts\n\n 12  -  const attempts = 3\n 12  +  const attempts = 5")
    }

    @Test func claudeCodeQuestionWithExplainedChoices() throws {
        let screen = """
         ☐ Database

         Which database should we use for the cache?

         ❯ 1. SQLite
              Simple, one file, no server
           2. Postgres
              Already running in production
           3. Type something.

         Enter to select · ↑/↓ to navigate · Esc to cancel
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.question == "Which database should we use for the cache?")
        #expect(prompt.choices.map(\.title) == ["SQLite", "Postgres", "Type something."])
        #expect(prompt.choices[0].detail == "Simple, one file, no server")
        #expect(prompt.choices[1].detail == "Already running in production")
        #expect(prompt.choices[2].detail == nil)
        #expect(prompt.context == "☐ Database")
    }

    @Test func codexApproval() throws {
        let screen = """
        • I need to run the migrations before testing.

          Would you like to run the following command?

          Reason: Run database migrations against the local dev database

          $ bin/rails db:migrate

        › 1. Yes, proceed (y)
          2. Yes, and don't ask again for this command (a)
          3. No, and tell Codex what to do differently (esc)

          Press enter to confirm or esc to cancel
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.choices.map(\.key) == ["1", "2", "3"])
        #expect(prompt.choices.map(\.shortTitle) == ["Yes, proceed", "Yes, and don't ask again for this command", "No, and tell Codex what to do differently"])
        // The Mac's rule takes the block just above choice one: here, the command.
        #expect(prompt.question == "$ bin/rails db:migrate")
        // With no line boxing the question in, what's above it on the screen.
        #expect(prompt.context == "• I need to run the migrations before testing.\n\n  Would you like to run the following command?\n\n  Reason: Run database migrations against the local dev database")
    }

    @Test func theTestAgentsPrompt() throws {
        let prompt = try #require(HerdrPrompt.parse("Do you want to proceed?\r\n 1. Yes\r\n 2. No\r\n Esc to cancel\r\n"))
        #expect(prompt.question == "Do you want to proceed?")
        #expect(prompt.choices.map(\.title) == ["Yes", "No"])
        #expect(prompt.context == nil)
    }

    @Test func nothingWithoutAFooter() {
        #expect(HerdrPrompt.parse("Steps:\n1. Build\n2. Test\n$ ") == nil)
        #expect(HerdrPrompt.parse("") == nil)
        // Claude Code working: its footer isn't a question's.
        #expect(HerdrPrompt.parse("⏺ Reading files…\n\n✻ Thinking… (esc to interrupt)\n") == nil)
    }

    @Test func nothingWhenChoiceOneScrolledAway() {
        let screen = """
        some output
           2. Yes, and don't ask again
           3. No

         Esc to cancel
        """
        #expect(HerdrPrompt.parse(screen) == nil)
    }

    // Screens as Claude Code 2.1.337 draws them (December 2026).

    @Test func claudeCodeTwoOneMovedNoBehindTab() throws {
        let screen = """
        ────────────────────────────────────────────────────────────
         Bash command

           touch made-by-bash.txt
           Create empty file made-by-bash.txt

         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and always allow access to /Users/me/app from this project
           3. Yes, and switch to auto mode · auto mode handles these prompts for you
           4. No

         Esc to cancel · Tab to amend · ctrl+x r to report unwanted prompt
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.choices.map(\.key) == ["1", "2", "3", "4"])
        // What follows " · " explains the choice.
        #expect(prompt.choices[2].title == "Yes, and switch to auto mode")
        #expect(prompt.choices[2].detail == "auto mode handles these prompts for you")
        #expect(prompt.highlighted == 0 && prompt.canAmend)
        // "No" takes words after arrows down to it and Tab.
        let no = try #require(prompt.refusal)
        #expect(no.key == "4")
        let down = Array("\u{1b}[B".utf8)
        #expect(prompt.amending(no) == [down, down, down, [0x09]])
        #expect(prompt.choices[0].presses == [[0x31]])
    }

    @Test func anEditIsReadAgainUntilItsChangesAreDrawn() throws {
        let screen = """
        ────────────────────────────────────────
         Edit file
         note.txt
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
        …
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌

         Do you want to make this edit to note.txt?
         ❯ 1. Yes
           2. Yes, and switch to accept edits for this session (shift+tab)
           3. No

         Esc to cancel · Tab to amend
        """
        #expect(try #require(HerdrPrompt.parse(screen)).isDrawn == false)
        let drawn = try #require(HerdrPrompt.parse(screen.replacingOccurrences(of: "\n…\n", with: "\n 1 -hello\n 1 +goodbye\n")))
        #expect(drawn.isDrawn)
        #expect(drawn.context == "Edit file\nnote.txt\n\n1 -hello\n1 +goodbye")
    }

    @Test func aChoiceOpenForWordsIsNotOfferedAgain() throws {
        // After Tab on No: the footer no longer offers it, and the choice takes words.
        let screen = """
         Do you want to make this edit to note.txt?
           1. Yes
           2. Yes, and switch to accept edits for this session (shift+tab)
         ❯ 3. No, and tell Claude what to do differently

         Esc to cancel · ctrl+x r to report unwanted prompt
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.highlighted == 2 && !prompt.canAmend && prompt.refusal == nil)
        #expect(prompt.choices[2].asksForWords)
    }

    @Test func aListWithoutNumbersIsChosenWithArrows() throws {
        let screen = """
        ────────────────────────────────────────
         Accessing workspace:

         /Users/me/new-project

         Quick safety check: Is this a project you created or one you trust? (Like your own code, a
         well-known open source project, or work from your team).

         Claude Code'll be able to read, edit, and execute files here.

         Security guide

         ❯ No, exit
           Yes, I trust this folder

         Enter to confirm · Esc to cancel
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.choices.map(\.title) == ["No, exit", "Yes, I trust this folder"])
        #expect(prompt.question?.hasPrefix("Quick safety check: Is this a project you created") == true)
        #expect(prompt.choices[0].presses == [[0x0d]])
        #expect(prompt.choices[1].presses == [Array("\u{1b}[B".utf8), [0x0d]])
        #expect(prompt.context?.hasPrefix("Accessing workspace:") == true)
    }

    @Test func planApprovalShowsThePlan() throws {
        let screen = """
          ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
           Plan: add a line "world" to note.txt

           Step

           1. Use the Edit tool on note.txt.
          ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌



          ──────────────────────────────────────
           Would you like to proceed?

           ❯ 1. Yes, and use auto mode
             2. Yes, manually approve edits
             3. Tell Claude what to change
                shift+tab to approve with this feedback

           ctrl+g to edit in Vim · ~/.claude/plans/a-plan.md
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.question == "Would you like to proceed?")
        #expect(prompt.choices.map(\.title) == ["Yes, and use auto mode", "Yes, manually approve edits", "Tell Claude what to change"])
        #expect(prompt.choices[2].asksForWords && prompt.choices[2].detail == "shift+tab to approve with this feedback")
        #expect(prompt.context == "Plan: add a line \"world\" to note.txt\n\nStep\n\n1. Use the Edit tool on note.txt.")
    }

    @Test func aQuestionRightUnderItsLineHasNothingAbove() throws {
        // The transcript above the line isn't what the question is about.
        let screen = """
        ⏺ Done with the first part.
        ────────────────────────────────────────
         Continue?
         ❯ 1. Yes
           2. No

         Esc to cancel
        """
        #expect(try #require(HerdrPrompt.parse(screen)).context == nil)
    }

    @Test func theLatestPromptWins() throws {
        let screen = """
         Do you want to proceed?
         ❯ 1. Yes
           2. No
         Esc to cancel
        first-answer-1

         Run the tests now?
         ❯ 1. Yes
           2. No

         Esc to cancel
        """
        let prompt = try #require(HerdrPrompt.parse(screen))
        #expect(prompt.question == "Run the tests now?")
    }
}

/// Terminals by the folder they run in, as the old app grouped them.
@Suite struct FolderTests {
    static func terminal(_ address: String, _ folder: String, status: String? = nil, parent: String? = nil, live: Bool = true) -> HerdrTerminal {
        var record: [String: JSON] = ["address": .string(address), "cwd": .string(folder), "state": live ? "live" : "finished"]
        if let status { record["status"] = ["state": .string(status), "app": "claude-code"] }
        if let parent { record["parent"] = .string(parent) }
        return HerdrTerminal(record: .object(record))
    }

    @Test func groupsAToZWithAgentsFirst() {
        let folders = HerdrFolder.group([
            Self.terminal("t1", "/Users/me/Desktop/hiking"),
            Self.terminal("t2", "/Users/me/Desktop/hiking", status: "working"),
            Self.terminal("t10", "/Users/me/Desktop/hiking", status: "blocked"),
            Self.terminal("t3", "/Users/me"),
            Self.terminal("t4", "/tmp/"),
            Self.terminal("t5", "/Users/me/api", live: false),
        ], home: "/Users/me")
        #expect(folders.map(\.name) == ["hiking", "Home", "tmp"])
        #expect(folders[0].items.map(\.terminal.address) == ["t2", "t10", "t1"])
        #expect(folders[0].path == "/Users/me/Desktop/hiking")
    }

    @Test func aRepeatedNameShowsItsParent() {
        let folders = HerdrFolder.group([
            Self.terminal("t1", "/Users/me/Desktop/hiking"),
            Self.terminal("t2", "/Users/me/Archive/hiking"),
            Self.terminal("t3", "/srv/app"),
        ], home: nil)
        #expect(folders.map(\.name) == ["app", "Archive/hiking", "Desktop/hiking"])
    }

    @Test func helpersSitUnderTheirAgent() {
        let folders = HerdrFolder.group([
            Self.terminal("t1", "/src/app", status: "working"),
            Self.terminal("t3", "/src/app/web", status: "working", parent: "t1"),
            Self.terminal("t2", "/src/app", status: "idle", parent: "t1"),
            // Its agent is gone, so it stands on its own.
            Self.terminal("t4", "/src/app", parent: "t9"),
        ], home: nil)
        #expect(folders.map(\.name) == ["app"])
        #expect(folders[0].items.map(\.terminal.address) == ["t1", "t4"])
        #expect(folders[0].items[0].helpers.map(\.address) == ["t2", "t3"])
    }

    @Test func homeNames() {
        #expect(HerdrFolder.name(of: "/Users/someone", home: nil) == "Home")
        #expect(HerdrFolder.name(of: "/home/me", home: "/home/me") == "Home")
        #expect(HerdrFolder.name(of: "~", home: nil) == "Home")
        #expect(HerdrFolder.name(of: "", home: nil) == "Unknown Folder")
        #expect(HerdrFolder.name(of: "/", home: nil) == "/")
    }
}

#if os(macOS)
/// Answering against a real engine in a private session. Skipped without `HC_SESSION=test-…`.
@MainActor @Suite struct AnswerEngineTests {
    @Test(.enabled(if: EngineTests.session != nil)) func aChoiceReachesTheAgentAtOnceAndNothingResizes() async throws {
        let store = EngineTests.makeStore()
        store.connect()
        defer { store.disconnect() }
        try await EngineTests.until("connecting") { store.isConnected }
        let space = try await store.newSpace(folder: "/tmp", name: "answer-test")
        let spaceID = try #require(store.layout.place(of: space)?.space.id)
        let ask = #"printf ' Do you want to proceed?\n ❯ 1. Yes\n   2. No\n\n Esc to cancel\n'; printf '\033]7501;state=blocked:app=claude-code\033\\'; stty -icanon -echo; k=$(dd bs=1 count=1 2>/dev/null); echo "GOT:$k"; printf '\033]7501;state=idle:app=claude-code\033\\'; exec sleep 60"#
        let agent = try await store.newTab(in: spaceID, argv: ["sh", "-c", ask])
        defer { Task { try? await store.close(agent); try? await store.close(space) } }
        try await EngineTests.until("the agent to block") { store.terminals[agent]?.status == .blocked }
        let prompt = try #require(HerdrPrompt.parse(try await store.read(agent)))
        #expect(prompt.choices.map(\.title) == ["Yes", "No"])
        let size = try #require(store.terminals[agent].map { ($0.cols, $0.rows) })

        let started = Date()
        try await store.type(prompt.choices[1].bytes, into: agent)
        try await EngineTests.until("the agent to go idle", seconds: 10) { store.terminals[agent]?.status == .idle }
        // `press` waits for ~3 s of quiet; typing doesn't.
        #expect(Date().timeIntervalSince(started) < 2)
        #expect(try await store.read(agent).contains("GOT:2"))
        #expect(store.terminals[agent].map { ($0.cols, $0.rows) }! == size)
    }
}
#endif
