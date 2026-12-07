# Perla for Mac

The Mac app: terminals and coding agents in one window, a menu bar item, and the agent your
iPhone and iPad connect to. It's a fork of the [Herdr desktop app](https://github.com/herdrdev/herdr-app)
(Rust + GPUI), and it runs on Herdr's terminal engine, [herdr-core](https://github.com/herdrdev/herdr-core).

## Build

You'll need Rust 1.95, Zig 0.16, and Xcode for the agent in `../ios`.

```sh
git submodule update --init      # Ghostty, from the repo root
cargo build --locked
cargo test
scripts/install-perla            # builds the app and the agent, installs ~/Applications/Perla.app
```

On first launch Perla offers to install herdr-core if it isn't there.

Source builds never send telemetry and never update themselves.

## Docs

`docs/` has Herdr's guides for commands, mods and labels. They apply to Perla as well.
`CHANGELOG.md` is Herdr's release history, which the app shows.
