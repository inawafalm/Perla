<p align="center">
  <img src="docs/logo.png" alt="Perla logo: a pearl in a shell" width="128">
</p>

<h1 align="center">Perla</h1>
<h3 align="center">Your Mac in your pocket.</h3>

Perla is a full terminal for your Mac, and for your coding agents, that goes everywhere with you. Run Claude Code,
Codex and any shell in real terminals on your Mac. Then pick them up on your iPhone or iPad: type, answer, steer,
or take over the whole Mac remotely.

![iOS 27.3+](https://img.shields.io/badge/iOS-27.3%2B-black?logo=apple)
![iPadOS](https://img.shields.io/badge/iPadOS-27.3%2B-black?logo=apple)
![macOS](https://img.shields.io/badge/macOS-Apple%20silicon-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)
![Rust](https://img.shields.io/badge/Rust-GPUI-B7410E?logo=rust&logoColor=white)
![Claude Code](https://img.shields.io/badge/Claude%20Code-supported-D97757?logo=claude&logoColor=white)
![Codex](https://img.shields.io/badge/ChatGPT%20Codex-supported-10A37F?logo=openai&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-private-242424?logo=tailscale&logoColor=white)
![License](https://img.shields.io/badge/license-Apache%202.0-blue)

<p align="center">
  <img src="docs/screenshots/mac.png" alt="Perla on Mac: spaces, agents and a Claude Code question answered with buttons" width="860">
</p>
<p align="center">
  <img src="docs/screenshots/iphone.png" alt="Projects on iPhone, with the agents that need you" width="250">
  <img src="docs/screenshots/iphone-terminal.png" alt="A live Claude Code terminal on iPhone" width="250">
  <img src="docs/screenshots/iphone-chat.png" alt="A Claude Code session as a chat on iPhone" width="250">
</p>
<p align="center">
  <img src="docs/screenshots/ipad.png" alt="Perla on iPad: projects beside a live terminal" width="420">
</p>

## A full terminal, on every screen

Not a chat that imitates a terminal: the real ones running on your Mac, on your iPhone and iPad.

- **The same sessions everywhere.** Spaces, tabs and splits from the Mac, live on your phone. Watching never resizes them; start typing and the phone takes over, and the Mac takes it back when you return.
- **Made for touch and keyboards.** A key bar with Esc, Ctrl, Tab and arrows, dictation, and full hardware keyboard support on iPad. Terminals fit the screen as they open.
- **Every agent, one place.** Claude Code, Codex (ChatGPT), Gemini and Grok run side by side, grouped by project. Each one can be a terminal or a clean chat.
- **Answer from anywhere.** When an agent asks to run a command or edit a file, Perla turns the question into buttons.
- **Know when you're needed.** Notifications, Live Activities and widgets tell you when an agent is waiting on you.
- **Projects.** Each project has its own chats, files, git changes and running dev servers.

## Remote access to your Mac

Your whole Mac, from your iPhone or iPad.

- **See and control the screen.** Stream the Mac's display and drive it by touch or as a trackpad, with your keyboard, and with the Mac's sound.
- **Everything on it.** Open apps and windows, browse files, see what's running and how busy the Mac is, change the volume, lock it or put it to sleep.
- **On iPad, like a laptop.** A session or the Mac's screen opens in a window of its own, with pointer and keyboard.
- **By voice.** Siri and Shortcuts can ask what your agents are doing, answer them, or control the Mac.
- **Private by design.** Your phone talks straight to your Mac over [Tailscale](https://tailscale.com), from anywhere. There's no Perla server in between.

## Bots and super bots

Agents you talk to like a person, with a memory and a journal, by text, voice note or a call.

- **They call you.** When something needs you, a bot can ring your iPhone: it shows who's calling and why,
  with Accept and Decline. Pick up and it tells you; miss it and what it wanted to say waits in the chat.
- **You call them.** Tap the phone in a bot's chat for a real spoken conversation. It runs on a realtime
  voice model (OpenAI or xAI), and anything the voice can't answer it asks the bot's brain on your Mac.
- **Voices of their own.** Each bot can speak in its own voice (ElevenLabs, OpenAI or xAI) and send voice notes.
- **Safe by choice.** Give a bot full access, read-only, or a short list of commands it may run, some only after you tap Approve.

A super bot looks after its projects for you. It studies each one and writes down what it knows, starts every
wake-up from how things stand, looks ahead each week, and remembers what you decided. It runs on Claude Code
or Codex in a terminal on your Mac, so you can open it and watch it work.

<p align="center">
  <img src="docs/screenshots/iphone-superbot.png" alt="A super bot's page: its projects and what it knows" height="500">
  <img src="docs/screenshots/iphone-superbot-2.png" alt="A super bot's weekly look-ahead" height="500">
  <img src="docs/screenshots/ipad-superbot.png" alt="A super bot on iPad" height="500">
</p>

## Get started

| Folder | What |
|---|---|
| [`mac/`](mac) | The Mac app (Rust + GPUI): terminals, agents, menu bar, and the agent your phone connects to |
| [`ios/`](ios) | The iPhone and iPad app, widgets, and the shared `PerlaKit` package (SwiftUI) |

### What you need

- **A Mac** with Apple silicon, and **Xcode 27.3** or later.
- **Rust 1.95** ([rustup](https://rustup.rs)) and **Zig 0.16** ([ziglang.org](https://ziglang.org/download/)) to build the Mac app.
- **An iPhone or iPad** on iOS 27.3 or later.
- **An Apple Developer Program membership** to sign the iPhone app (it uses push notifications and an app group).
- **[Tailscale](https://tailscale.com)** on the Mac and the phone, signed in to the same account (the free plan is fine).
- **Your coding agents** on the Mac: [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [Codex](https://github.com/openai/codex), or any other, installed and signed in.
- *Optional:* an **OpenAI or xAI API key** for calls with bots, and an ElevenLabs, OpenAI or xAI key for their voices.

### Install

Connect your iPhone or iPad to the Mac with a cable, then:

```sh
git clone --recursive https://github.com/inawafalm/Perla.git
cd Perla
./install.sh
```

The installer walks you through it in the terminal:

1. **Checks** what Perla needs, and says how to get anything missing.
2. **Makes the app yours**: it asks once for your Apple team (it finds it in your keychain) and a bundle id.
3. **Installs the Mac app** in `~/Applications`, with the agent your phone talks to.
4. **Installs the phone app** on your connected iPhone or iPad (pick one with the arrow keys).

Then **pair**:

1. Open Perla on the Mac. For remote access, allow **Screen Recording** and **Accessibility** when it asks.
2. In Perla's **Settings ▸ Phone**, turn on **Allow phones to connect**. It shows a QR code and a 6-digit code.
3. Scan the QR code with the iPhone's camera, or type the Mac's name and the code in Perla on the phone.
4. Open a project on the phone and start Claude Code or Codex in it, or open a terminal.

`./install.sh mac` and `./install.sh phone` do one side only; `./install.sh check` only checks.

*Optional:*

- **Notifications.** Make an APNs key (`.p8`) at developer.apple.com and give it to the Mac:
  `~/Applications/Perla.app/Contents/Helpers/perladev-agent apns-key AuthKey_KEYID.p8 KEYID YOURTEAMID`.
- **Calls and voices.** On the phone, open **Settings ▸ Voices** and add your OpenAI or xAI key, then make a bot and give it a voice.

### Staying up to date

Perla looks for new commits in this repository. When there's an update, Perla on the Mac says what it's for
(the Mac app, the iPhone and iPad app, or both) and offers **Update**. That opens a terminal tab that pulls the
update and reinstalls only what changed.

**Changed Perla yourself?** Then the button is **Update with Claude** (or Codex). Your own agent merges the update
into your changes, keeps them, and reinstalls. From a terminal: `./install.sh update`.

## Built on Herdr

Perla's Mac app is a fork of [Herdr](https://github.com/herdrdev/herdr-app), the terminal app for coding agents,
and runs on Herdr's engine, [herdr-core](https://github.com/herdrdev/herdr-core). Thanks to the Herdr authors
for their work. Perla isn't affiliated with Herdr, Anthropic or OpenAI.

## License

[Apache 2.0](LICENSE). See [NOTICE](NOTICE) for what comes from Herdr, and `mac/THIRD-PARTY-NOTICES` for bundled libraries.

<sub>Topics: `claude-code` `codex` `chatgpt` `ai-agents` `coding-agents` `terminal` `terminal-emulator` `mobile-terminal` `remote-desktop` `remote-access` `ios` `ipados` `macos` `swiftui` `rust` `gpui` `tailscale` `remote-control` `herdr`</sub>
