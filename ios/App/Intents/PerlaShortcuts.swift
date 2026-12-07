import AppIntents

/// What you can say to Siri with no setup. An app gets ten; every other command is in the Shortcuts app.
///
/// A phrase is a promise to people who already say it: add new ones, don't reword or remove these.
struct PerlaDevShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AskClaudeIntent(), phrases: ["Ask Claude in \(.applicationName)", "Tell Claude with \(.applicationName)"],
                    shortTitle: "Ask Claude", systemImageName: "sparkles")
        AppShortcut(intent: AgentsStatusIntent(),
                    phrases: ["What are my agents doing in \(.applicationName)", "Check my agents in \(.applicationName)",
                              "What are the agents doing on \(\.$mac) in \(.applicationName)"],
                    shortTitle: "Agents", systemImageName: "person.2.wave.2")
        AppShortcut(intent: AnswerAgentIntent(),
                    phrases: ["Answer my agent in \(.applicationName)", "\(\.$answer) my agent in \(.applicationName)"],
                    shortTitle: "Answer Agent", systemImageName: "checkmark.bubble")
        AppShortcut(intent: MessageAgentIntent(), phrases: ["Message my agent in \(.applicationName)", "Tell my agent with \(.applicationName)"],
                    shortTitle: "Tell Agent", systemImageName: "text.bubble")
        AppShortcut(intent: MacStatusIntent(),
                    phrases: ["How is my Mac in \(.applicationName)", "\(.applicationName) Mac status", "How is \(\.$mac) in \(.applicationName)"],
                    shortTitle: "Mac Status", systemImageName: "gauge.with.needle")
        AppShortcut(intent: LockMacIntent(), phrases: ["Lock my Mac with \(.applicationName)", "Lock \(\.$mac) with \(.applicationName)"],
                    shortTitle: "Lock Mac", systemImageName: "lock.fill")
        AppShortcut(intent: OpenMacScreenIntent(),
                    phrases: ["Show my Mac screen in \(.applicationName)", "Show the screen of \(\.$mac) in \(.applicationName)"],
                    shortTitle: "Mac Screen", systemImageName: "display")
        AppShortcut(intent: SleepMacDisplayIntent(),
                    phrases: ["Sleep my Mac display with \(.applicationName)", "Sleep the display of \(\.$mac) with \(.applicationName)"],
                    shortTitle: "Sleep Display", systemImageName: "moon")
        AppShortcut(intent: PlayPauseMacIntent(), phrases: ["Pause my Mac with \(.applicationName)"],
                    shortTitle: "Play/Pause", systemImageName: "playpause.fill")
        AppShortcut(intent: RunMacShortcutIntent(), phrases: ["Run a Mac shortcut with \(.applicationName)"],
                    shortTitle: "Mac Shortcut", systemImageName: "square.2.layers.3d")
    }
}
