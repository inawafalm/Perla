import AppIntents
import Foundation
import PerlaKit

// Running things on a Mac: a shell command, one of the Mac's own shortcuts, and git in a project.

struct RunCommandOnMacIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Command on Mac"
    static let description = IntentDescription(
        "Runs a shell command in a new terminal on a Mac. The command keeps running there after this returns, and you can be notified when it ends.",
        categoryName: "Commands", searchKeywords: ["shell", "terminal", "script", "run tests", "build"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Command", description: "The shell command, exactly as you'd type it in a terminal, such as npm test.")
    var command: String

    @Parameter(title: "Project", description: "The project whose folder to run it in. Leave empty to run it in the home folder.")
    var project: ProjectEntity?

    @Parameter(title: "Mac", description: "The Mac to run it on when no project is given. Leave empty for your default Mac.")
    var mac: MacEntity?

    @Parameter(title: "Notify When It Ends", description: "Sends a notification with how the command ended.", default: true)
    var notify: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Run \(\.$command) in \(\.$project)") {
            \.$mac
            \.$notify
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { throw IntentFailure("There's no command to run.") }
        let target: AppModel, folder: String?
        if let project {
            let place = try await project.location()
            target = place.mac
            folder = place.path
        } else {
            target = try await IntentMacs.ready(mac)
            folder = nil
        }
        // A command can do anything on the Mac, so hear it back first.
        try await requestConfirmation(dialog: "Run “\(line)” on \(target.displayName)\(project.map { " in \($0.name)" } ?? "")?")
        guard case .terminalInfo = try await IntentMacs.ask(target, .run(command: line, cwd: folder, title: nil, notify: notify)) else {
            throw IntentMacs.unexpected
        }
        return .result(dialog: notify ? "Started on \(target.displayName). You'll get a notification when it ends."
                                      : "Started on \(target.displayName).")
    }
}

struct RunMacShortcutIntent: AppIntent {
    static let title: LocalizedStringResource = "Run Mac Shortcut"
    static let description = IntentDescription(
        "Runs a shortcut from the Shortcuts app on a Mac, there on the Mac, and returns what it outputs. Not for shortcuts on this iPhone.",
        categoryName: "Commands", searchKeywords: ["automation", "Shortcuts app", "workflow"], resultValueName: "Shortcut Output")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Shortcut", description: "The shortcut's name as the Shortcuts app on the Mac shows it.")
    var shortcut: String

    @Parameter(title: "Mac", description: "The Mac to run it on. Leave empty for your default Mac.")
    var mac: MacEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Run the shortcut \(\.$shortcut) on \(\.$mac)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let mac = try await IntentMacs.ready(mac)
        guard case .shortcuts(let names) = try await IntentMacs.ask(mac, .shortcuts) else { throw IntentMacs.unexpected }
        let name = try await NameMatch.one(shortcut, among: names, name: { $0 },
                                           missing: "There's no shortcut called \(shortcut) on \(mac.displayName).") {
            try await $shortcut.requestDisambiguation(among: $0, dialog: "Which shortcut?")
        }
        // A shortcut can take minutes.
        let output = try await outlasting("Running \(name) on \(mac.displayName)") {
            guard case .text(let output) = try await IntentMacs.ask(mac, .shortcutRun(name: name), timeout: 900) else {
                throw IntentMacs.unexpected
            }
            return output
        }
        return .result(value: output, dialog: "\(output)")
    }
}

extension RunMacShortcutIntent: LongRunningIntent {}

// MARK: - Git

struct GitStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Git Status"
    static let description = IntentDescription(
        "Says which branch a project is on, how far it is ahead of or behind its remote, and which files have uncommitted changes.",
        categoryName: "Git", searchKeywords: ["what changed", "uncommitted", "branch", "repository"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Project", description: "The project to look at. Each project is on one of your Macs.")
    var project: ProjectEntity

    static var parameterSummary: some ParameterSummary { Summary("Get the git status of \(\.$project)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let (mac, path) = try await project.location()
        guard case .gitStatus(let status) = try await IntentMacs.ask(mac, .gitStatus(repo: path)) else { throw IntentMacs.unexpected }
        var text = "\(project.name) is on \(status.branch)"
        if status.ahead > 0 { text += ", \(status.ahead) ahead" }
        if status.behind > 0 { text += ", \(status.behind) behind" }
        if status.files.isEmpty {
            text += ", with nothing to commit."
        } else {
            let names = status.files.prefix(5).map { URL(fileURLWithPath: $0.path).lastPathComponent }
            let more = status.files.count - names.count
            text += ", with \(status.files.count) changed file\(status.files.count == 1 ? "" : "s"): "
                + names.joined(separator: ", ") + (more > 0 ? " and \(more) more." : ".")
        }
        return .result(value: text, dialog: "\(text)")
    }
}

struct GitCommitIntent: AppIntent {
    static let title: LocalizedStringResource = "Git Commit"
    static let description = IntentDescription(
        "Commits a project's changes on its Mac with your message. Nothing is pushed; use Git Push for that.",
        categoryName: "Git", searchKeywords: ["save changes", "check in"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Project", description: "The project to commit in. Each project is on one of your Macs.")
    var project: ProjectEntity

    @Parameter(title: "Message", description: "The commit message, one line saying what changed.")
    var message: String

    @Parameter(title: "Include All Changes",
               description: "On commits every changed and new file. Off commits only what's already staged.", default: true)
    var includeAll: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Commit \(\.$project) with \(\.$message)") { \.$includeAll }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let (mac, path) = try await project.location()
        guard case .gitStatus(let status) = try await IntentMacs.ask(mac, .gitStatus(repo: path)) else { throw IntentMacs.unexpected }
        guard !status.files.isEmpty else { throw IntentFailure("There's nothing to commit in \(project.name).") }
        let staged = status.files.count { $0.hasStagedChange }
        guard includeAll || staged > 0 else {
            throw IntentFailure("Nothing is staged in \(project.name). Turn on Include All Changes to commit every change.")
        }
        if includeAll { try await IntentMacs.ask(mac, .gitStage(repo: path, paths: ["."])) }
        guard case .text(let output) = try await IntentMacs.ask(mac, .gitCommit(repo: path, message: message), timeout: 60) else {
            throw IntentMacs.unexpected
        }
        let count = includeAll ? status.files.count : staged
        return .result(value: output, dialog: "Committed \(count) file\(count == 1 ? "" : "s") in \(project.name) on \(status.branch).")
    }
}

struct GitPushIntent: AppIntent {
    static let title: LocalizedStringResource = "Git Push"
    static let description = IntentDescription(
        "Pushes a project's current branch from its Mac to its remote, publishing its commits to everyone who uses that remote.",
        categoryName: "Git", searchKeywords: ["upload", "publish commits"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Project", description: "The project to push. Each project is on one of your Macs.")
    var project: ProjectEntity

    static var parameterSummary: some ParameterSummary { Summary("Push \(\.$project)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let (mac, path) = try await project.location()
        guard case .gitStatus(let status) = try await IntentMacs.ask(mac, .gitStatus(repo: path)) else { throw IntentMacs.unexpected }
        let commits = status.ahead > 0 ? " with \(status.ahead) new commit\(status.ahead == 1 ? "" : "s")" : ""
        try await requestConfirmation(dialog: "Push \(status.branch) of \(project.name)\(commits)?")
        let output = try await outlasting("Pushing \(project.name)") {
            guard case .text(let output) = try await IntentMacs.ask(mac, .gitPush(repo: path), timeout: 300) else {
                throw IntentMacs.unexpected
            }
            return output
        }
        return .result(value: output, dialog: "Pushed \(status.branch) of \(project.name).")
    }
}

extension GitPushIntent: LongRunningIntent {}

struct GitPullIntent: AppIntent {
    static let title: LocalizedStringResource = "Git Pull"
    static let description = IntentDescription(
        "Brings a project on its Mac up to date with its remote. It only fast-forwards, so it never merges or overwrites local work.",
        categoryName: "Git", searchKeywords: ["update", "fetch", "sync"])
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Project", description: "The project to update. Each project is on one of your Macs.")
    var project: ProjectEntity

    static var parameterSummary: some ParameterSummary { Summary("Pull \(\.$project)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let (mac, path) = try await project.location()
        let output = try await outlasting("Pulling \(project.name)") {
            guard case .text(let output) = try await IntentMacs.ask(mac, .gitPull(repo: path), timeout: 300) else {
                throw IntentMacs.unexpected
            }
            return output
        }
        let upToDate = output.localizedCaseInsensitiveContains("up to date")
        return .result(value: output, dialog: upToDate ? "\(project.name) was already up to date." : "Pulled \(project.name).")
    }
}

extension GitPullIntent: LongRunningIntent {}
