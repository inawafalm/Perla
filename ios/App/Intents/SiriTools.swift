import AppIntents

// Siri's model, in iOS 27.3, can run a command by itself only when the command is a tool. It reads the
// command's title, description and parameters to decide when to call it and how to fill it in, and
// what the command returns or throws to decide what to say next.
//
// Every command here is one, and each works whenever it's called: it connects to the Mac itself and
// says why when it can't. The ones that can change a Mac for the worse keep their confirmation.

// AgentIntents.swift
extension AgentsStatusIntent: ToolIntent {}
extension MessageAgentIntent: ToolIntent {}
extension StopAgentIntent: ToolIntent {}
extension AnswerAgentIntent: ToolIntent {}
extension AskClaudeIntent: ToolIntent {}

// BotIntents.swift
extension AskBotIntent: ToolIntent {}

// CommandIntents.swift
extension RunCommandOnMacIntent: ToolIntent {}
extension RunMacShortcutIntent: ToolIntent {}
extension GitStatusIntent: ToolIntent {}
extension GitCommitIntent: ToolIntent {}
extension GitPushIntent: ToolIntent {}
extension GitPullIntent: ToolIntent {}

// MacIntents.swift
extension LockMacIntent: ToolIntent {}
extension SleepMacDisplayIntent: ToolIntent {}
extension SleepMacIntent: ToolIntent {}
extension RestartMacIntent: ToolIntent {}
extension ShutDownMacIntent: ToolIntent {}
extension KeepMacAwakeIntent: ToolIntent {}
extension SetMacVolumeIntent: ToolIntent {}
extension MuteMacIntent: ToolIntent {}
extension PlayPauseMacIntent: ToolIntent {}
extension SkipTrackOnMacIntent: ToolIntent {}
extension MacStatusIntent: ToolIntent {}
extension TopProcessesOnMacIntent: ToolIntent {}
extension OpenMacScreenIntent: ToolIntent {}
extension OpenMacAppIntent: ToolIntent {}
extension QuitMacAppIntent: ToolIntent {}
extension GetMacClipboardIntent: ToolIntent {}
extension SetMacClipboardIntent: ToolIntent {}

// DevServerIntents.swift
extension DevServersOnMacIntent: ToolIntent {}
extension OpenDevServerIntent: ToolIntent {}
extension StopDevServerIntent: ToolIntent {}
