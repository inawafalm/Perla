# Perla for iPhone and iPad

Your Macs and everything running on them, on iPhone, iPad and iPhone Duo. It looks like the Herdr
window: spaces and agents on the left, tabs and terminals in the middle. An iPhone has three tabs.
Terminals is the left part (the spaces, then the agents by what they're doing), and opening one shows its
terminal with its space's tabs along the top. Bots is your chats with your bots. Mac opens streaming,
volume, apps, processes, files and the rest. On a wide screen the list is a sidebar with all three in it.

The Mac side is the Perla app, a fork of Herdr in `../mac`. It
starts the Perla Agent from this project, which serves the phone over Tailscale.

## In this folder

| Folder | What |
|---|---|
| `App/` | The iPhone, iPad and Duo app |
| `Widgets/` | Widgets and the Live Activity (Apple requires their own target) |
| `Agent/` | The Perla Agent, the Mac helper the phone talks to |
| `PerlaKit/` | Code both share: the protocol, the link to Herdr's engine, screen streaming |
| `UITests/` | Tests that drive the app on a simulator against a private Mac side |
| `Scripts/` | `generate.sh` rebuilds the Xcode project from `project.yml`; `test-herdr-mode.sh` runs the UI tests; `test-bots.sh` checks bots |

Open `PerlaDev.xcodeproj`. Schemes: **PerlaDev** (run on your iPhone) and **PerlaAgent** (the Mac helper).

## Ports

The agent listens on 7878 (the app), 7879 (screen streaming) and 7880 (Herdr's terminals), Tailscale
and loopback only. One pairing covers all three.

## Siri

The app is for iOS 27.3 and later, where Siri can run an app's commands by itself. Build it with an Xcode that has
the iOS 27.3 SDK (Xcode 27.3 or later).

`App/Intents/` holds the commands: the Mac itself (lock, sleep, volume, apps, clipboard), its agents (status,
tell, answer, stop), its bots (ask), commands and Mac shortcuts, and git in a project. Each is a Siri tool (`SiriTools.swift`),
so the titles and descriptions there are what Siri reads to decide when to use one.

`App/Skills.skillsbundle` tells Siri how to combine them: one `SKILL.md` for agents, one for bots, one for
controlling a Mac, one for working on a project. Xcode compiles it into the app; `Skills.skillsc` in the built app's
`Metadata.appintents` shows it did.

Each command takes the Mac it's for. With none it goes to the default Mac, chosen in Settings ▸ Siri & Shortcuts
once there's more than one Mac; until then it's the Mac you last opened. A Mac is known by the id its agent gives
it, so it's the same Mac on every device.

After changing a command or a skill, build and run `xcrun sirimetadataanalyzer` on the built app.

`ONLY_CLASS=SiriIntentTests Scripts/test-herdr-mode.sh` runs the commands the way Siri does, against a private
Mac side. Like the other UI tests it needs an iOS 27.3 simulator.

## Bots

A bot is an agent you talk to like a person: it has a name, a personality, a memory and a journal, and it
works the way you do, by starting and steering coding agents. Bots have their own tab; the plus makes
one, and a row opens its chat (text and voice notes).

On the Mac each bot is a folder, `~/Perla/bots/<name>/`:

| File | What |
|---|---|
| `SOUL.md` | Who it is. You write it; it may suggest changes |
| `MEMORY.md` | Lasting facts it keeps |
| `journal/2026/11/17.md` | What it did that day; `journal/2026/11.md` and `journal/2026.md` sum up a month and a year |
| `chat/2026-11.jsonl`, `chat/voice/` | Every message between you, and your voice notes |
| `bot.json` | Its name, what it's for, which agent thinks for it and with which model, its projects, its voice, whether it hears about agents |
| `CLAUDE.md`, `AGENTS.md` | Its instructions, written by Perla each time it starts |

Its brain is an agent program (Claude Code unless you choose another) running in that folder in a terminal
of Herdr's engine called `bot-<name>`, so you can open it and watch. What you say is typed into that
terminal, and it answers with `perla say`, which is the agent under another name in `~/Perla/bin`.
`Agent/Bots.swift` is the Mac side, `PerlaKit/Sources/PerlaKit/Bots.swift` what both sides share,
`App/Views/Bots/` the screens. The list of bots and a chat are laid out as Messages lays out its own,
with the system's components only, so they follow the phone's appearance and fit every screen, an
iPhone Duo's side bar included. `perladev://bot` opens the list and `perladev://bot/<id>` a chat.

A bot can be hired for projects. It's then told which are its own, its brain may work in their folders,
and it hears about the agents working in them instead of every agent on the Mac.

A bot can have a voice of its own. Settings ▸ Voices takes your API key for ElevenLabs, OpenAI, xAI, or
any service that answers OpenAI's speech API at an address you give; the key is kept on the Mac
(`~/.perladev/voice.json`, or `perladev-agent voice-key <provider> <key>` from the Mac) and never shown
again. The provider's speech model is chosen there too, from the models the provider itself lists for your
key that day. A bot's page chooses its voice, with a sample of each. The Mac asks the provider to say a message
the first time you listen to it, and keeps the audio beside the chat. Without a voice, the phone's own
reads it. `Agent/Voice.swift` is the Mac side.

Talking with a bot is a hybrid: write and have the answers read aloud, or call it. A call (the phone in
its chat, or `perladev://call/<id>`) is speech to speech. The phone sends its microphone's sound to the
Mac and plays what comes back; the Mac holds the line to a realtime voice model, OpenAI's
`gpt-realtime-2.1` or its mini, or xAI's `grok-voice-latest`, set up as the bot from its files. What
the voice doesn't know or can't do it asks the bot's brain, and says the answer. Both sides of a call
are kept in the chat. `Agent/Calls.swift` and `Agent/Realtime.swift` are the Mac side,
`App/Model/BotCall.swift` the handset. OpenAI's realtime models also read messages aloud, in place of
its older speech models.

A bot can send voice messages (`perla say --voice`), and its page sets how it answers: with voice
messages, in writing, or whichever fits. It can also call you (`perla call "…"`): the phone shows who's
calling and why, with Accept and Decline. Picked up, it says it; declined or rung out, what it wanted to
say is left in the chat, aloud unless it's set to write. With Perla closed, a call arrives as a
notification, not a ring.

**Read only.** A bot's page has Access: Can Change Things, or Read Only. A read-only bot reads its
projects (files, `rg`, `git -C <folder> log|status|diff|show|branch|blame|ls-files|grep`, `hc ls|get|read`)
and writes only in its own folder. It needs Claude Code as its brain, which is started with
`--permission-mode dontAsk --settings ~/.perladev/bot-<id>-readonly.json --setting-sources project
--strict-mcp-config`: nothing is asked, what isn't allowed is refused, your own settings, plugins and
connected services stay out, and its shell commands run in the system's sandbox with its projects
unwritable and `~/.perladev` unreadable. Only a plain `perla say "…"` or `perla call "…"` leaves the
sandbox. On a call it gets no Mac-control tools. The setting is also kept in `~/.perladev/bots-readonly.json`,
outside the bot's reach. To check one, ask it to create a file in a project: it's refused.

**Operator.** The third Access. An operator is held as a read-only bot is, and acts through two lists of
commands on its page: Runs on Its Own, and Asks You First. A line starts with a program's whole path
(`~/` is your home) or its bare name, and lets through that command with any words added after it:
`~/game/admin.sh cpu` allows `admin.sh cpu 6`, not `admin.sh cpuinfo`. The bot never runs them itself.
It asks the agent, `perla run <command>`, which splits the command into words with quotes and nothing
else (a pipe, `&&`, a variable or a wildcard is refused), checks the words against the lists, and runs
the program without a shell, in the script's own folder, with your login shell's PATH. One from the
first list runs at once and prints what it said. One from the second is put to you in the chat exactly as
it will run, with Approve and No; nothing runs until you tap Approve, and the chat keeps "Ran: …". What
runs is what the agent kept when it was asked (`~/.perladev/bot-<id>-waiting.json`), not what the chat
says, and a held bot can't write its chat. The lists are kept in `~/.perladev/bots-operator.json`,
outside the bot's reach; a bot whose own `bot.json` says operator and isn't in that book only looks.
`Agent/BotRunner.swift` runs the commands, `PerlaKit/Sources/PerlaKit/BotCommands.swift` reads them.

**Wake-ups.** A bot thinks only when something wakes it, so it sets its own: `perla wake in 20m "…"`,
`perla wake at 2026-12-09 23:00 "…"`, `perla wake every 2h "…"`, `perla wake every day 09:00 "…"`,
`perla wake every sunday 10:00 "…"`, with `perla wake ls` and `perla wake rm <number>`. When one is due
its note is typed to the brain as `<perla event="wake">`. With `--check "<command>"` the agent runs the
command first and the bot sleeps on while it prints nothing and succeeds; when it prints something or
fails the bot gets `<perla event="alarm">` with what it said, once, and again when that changes or goes
quiet. So watching something costs nothing while all is well. A full bot's check is a line for the shell;
an operator's must be one of the commands it runs on its own; a read-only bot has none. Wake-ups are kept
in `~/.perladev/bot-<id>-wakes.json`, looked at every 20 seconds, and outlast a restart; one missed
while the Mac slept comes once. A bot's page lists them under Wake-Ups, where a swipe removes one.

**Questions and pictures.** `perla ask "…" --choices "One" "Two"` puts a question in the chat with a
button for each answer (Yes and No when none are given). Your tap is saved as your message and typed to
the brain as `<perla from="you" answers="the question">One</perla>`; writing back instead retires the
buttons. `perla say --image <file> "…"` sends a JPEG, PNG, HEIC, GIF or WebP under 8 MB, told from the
file's first bytes, kept in `chat/media/` and shown in the chat, where a tap opens it full size.

**Approvals.** Every question a bot asked that still waits for you comes with the list of bots
(`Bot.questions`, kept by `BotMessage.open(in:)`: a tap answers its own question, writing back answers
the plain ones before it, a command waits for its tap). The phone counts them on an Approvals button in
the toolbar, in both looks, and lists them in one sheet with their buttons (`BotApprovals.swift`). A bot
is told a question doesn't stop it: it carries on with what doesn't depend on the answer.

**Home.** The Modern look opens on Home (`homeList` in `ModernLibrary.swift`), which starts no chat: it
shows what needs you (bots' questions, sessions that stopped on a question, what finished unread), the
sessions last active, and the workspaces and agents to go into, each with See All to its own tab.

**Dev servers.** Home lists what the Macs' projects serve right now, such as `npm run dev` on port 3000
(`serverRow` in `ModernLibrary.swift`, asked for every 15 seconds while Home is on screen). It shows a
port somebody chose (under 49152, not a database) whose process was started in a project's folder; See
All opens the Mac's Dev Servers screen, which has everything that listens and the way to stop one. A tap
opens the browser at `AppModel.address(ofPort:localOnly:)` in `DevServers.swift`: the port itself at the
address the phone reaches the Mac at (its Tailscale address) when the server answers there, else a port
the Mac passes on, which is what a server that only listens on localhost needs.

**Normal and super.** A bot's page has Kind. A normal bot talks with you and helps when you ask; given
projects, it works in them and keeps what it learns in MEMORY.md. A super bot manages its projects:
everything under Knowing a project is for super bots only. Bots are normal unless you choose super
(`BotKind`, `kind` in `bot.json`). Made super, a bot learns each project it hasn't written about; made
normal again, it loses the look ahead Perla set, its status commands stay kept but aren't run, and
`perla status` and Learn It are refused with why.

**Knowing a project.** The same for every super bot and every project; nothing here is about one project.
A super bot given a project is told to learn it (`<perla event="learn">`): it reads what the project holds
and writes three files in its own folder, `projects/<name>/MAP.md` (what the project is, how it works,
where things live, its rules), `PLAYBOOK.md` (how things were done, a "when this happens, prepare that"
table, and how you decide) and `CALENDAR.md`. Then it tells you what it knows and asks what it couldn't
find. A project counts as learned from when its map was written; the bot's page shows that under What
It Knows, with Learn It Again and the three files to read and correct. With its first project a bot
also gets one wake-up from Perla, on the first morning of the week: read the calendar, look 14 days
ahead, and set wake-ups for what's coming. Removed, it stays removed.

Each project can have a **status command**: one plain command that only looks and prints how the
project stands. This Mac runs it and puts what it said on top of every wake-up, and `perla status`
prints it on demand, so a bot starts from what is true now. You write it on the project's page, or the
bot proposes it (`perla status set <project> <command>`) and you tap Approve in the chat. They're kept
in `~/.perladev/bots-status.json`, out of the bot's reach, since the Mac runs them unasked.
`perla changes [project]` says what happened since the bot last asked: commits and work not yet
committed in a repository (or in each repository of a folder of them), and files that changed
elsewhere. Every answer you tap is added by the Mac to `DECISIONS.md` in the bot's folder, which a
held bot can read and not edit.

The bots list shows them one under another, or By Project (the menu at the top): each project with the
bots hired for it. Projects are chosen from suggestions (where your terminals are open, then git
projects) and the Mac's Desktop, with any folder under your home a few taps further in. On a call a bot
you rang picks up with a short hello and listens.

Voice in the chat works as an audio message does in Messages. Tap the waveform in the field and it records
at once, with what you're saying drawn in red and a Stop button; stopped, the recording stays in the field
to play, add to (+), drop (✕) or send. Or hold the waveform, talk, and let go to send. In a bubble a note
has its real shape (read from its sound when it's the bot's), plays and pauses, follows a finger dragged
along it, counts up while it plays, and its Play button held offers 1x, 1.25x, 1.5x and 2x. What was said
is behind Show Transcript under it, hidden until you ask.

A voice note is turned into words on the phone, in the phone's language, before it's sent. Siri's Ask Bot
command sends what you say and reads the answer back.

`Scripts/test-bots.sh` checks the Mac side against a private agent and engine, with a small script
standing in for the brain.

## Changing the project

Edit `project.yml`, then run `Scripts/generate.sh`. Don't edit the `.xcodeproj` by hand.

## Installing the Mac side

From `mac/`: `scripts/install-perla`. It builds the app and this project's agent and puts
`Perla.app` in `~/Applications`.
