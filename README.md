# Headroom

A small macOS menu bar app that shows how much room you have left on your AI coding plans.

The menu bar shows one ring and one number: the limit closest to running out, across every provider. Click it for three short tabs: Limits, Today and Sessions.

<p>
  <img src="docs/proof/panel-light.png" width="280" alt="Limits tab, light mode">
  <img src="docs/proof/today-light.png" width="280" alt="Today tab, light mode">
  <img src="docs/proof/sessions-dark.png" width="280" alt="Sessions tab, dark mode">
</p>

<img src="docs/proof/pill-dark.png" width="330" alt="The menu bar pill: a red ring and 0%">

Project names in these screenshots are hidden with `HEADROOM_REDACT=1`.

## What it shows

- **Limits tab.** One block per provider and quota group (Claude, Codex, Antigravity's Gemini and Claude/GPT groups, Grok, Cursor, anything tokscale reports). Each limit has a thin bar, % left and when it resets. When your pace says a limit runs out before it resets, it says "Runs out in about 3h".
- **Today tab.** Total cost and tokens, the last seven days as small bars, today's top model, and below it **Now**: agent sessions that wrote a message in the last five minutes, with project, model, elapsed time and cost so far.
- **Sessions tab.** Today's sessions. Click one for tokens in, out and cache, cost, duration, model and project.

The pill is grey normally, amber under 20% left and red under 5% left. Choose which providers count toward the pill in the `…` menu.

<img src="docs/proof/session-light.png" width="300" alt="Session detail">

## How it works

Headroom does not read any provider itself. It runs [tokscale](https://github.com/junhoyeo/tokscale), a Rust CLI with accurate quota and session data, and draws its JSON:

| Section | Command | How often |
|---|---|---|
| Limits | `tokscale usage --json` | every 60 s open, 5 min closed; on open if over 60 s old |
| Today | `tokscale graph --week` | every 5 min open, 30 min closed; on open if over 2 min old |
| Now, Sessions | `tokscale sessions --json --today` | every 5 min open, 30 min closed; on open if over 2 min old |

Week sessions and the 30-day graph refresh every 30 min open and 2 h closed. Only one tokscale process runs at a time.

Every call runs off the main thread with a timeout. The last reading is saved to `~/Library/Application Support/Headroom/`, so the panel never goes blank: it shows "Updated 40s ago" instead. The forecast uses your recent pace when Headroom has seen a reading 15 to 90 minutes earlier, and the average pace since the window opened otherwise.

## Install

Requirements: a Mac with Apple silicon (M1 or newer) and macOS 14 or later. You do not need Xcode or Rust.

Paste this in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/stevmolina/headroom/main/install.sh | bash
```

It downloads the latest release, checks its checksum, installs `Headroom.app` into `/Applications` and opens it. Run the same command again to update. The app carries its own copy of tokscale.

There is no download button on purpose. macOS blocks an app downloaded in a browser unless the developer pays Apple for a certificate. The Terminal command does not trigger that block, so the app opens normally.

On macOS 27 a new menu bar item can start in the overflow (the `«` button). With a menu bar manager such as [holzBar](https://github.com/holzcloud/holzBar), set Headroom to Visible. The released app is signed ad hoc, not with a developer identity, and on macOS 27 some managers hide an ad-hoc app even when it is set to stay visible. If yours does, drag the item out of the overflow by hand with Cmd-drag, or build from source with your own signing identity (below).

Installer options (environment variables): `HEADROOM_VERSION=v0.1.42` installs a specific release, `HEADROOM_INSTALL_DIR=$HOME/Applications` installs elsewhere, `HEADROOM_NO_OPEN=1` skips opening the app.

## Build from source

Requirements: macOS 14 or later, **full Xcode** from the App Store (the Command Line Tools alone are not enough: on the macOS 27 SDK, SwiftUI's `@State` is a macro whose plugin ships only in Xcode.app), and Rust to build tokscale.

```bash
# 0. Point the tools at Xcode (once)
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer

# 1. tokscale with `sessions --json` (until it ships upstream)
git clone https://github.com/stevmolina/tokscale && cd tokscale
git checkout integration/headroom
cargo build --release -p tokscale-cli
mkdir -p ~/.local/bin && cp target/release/tokscale ~/.local/bin/

# 2. Headroom
git clone https://github.com/stevmolina/headroom && cd headroom
scripts/bundle.sh          # builds Headroom.app, installs to /Applications and opens it
```

A build from source looks for tokscale in `~/.local/bin`, `/opt/homebrew/bin`, `/usr/local/bin` and `~/.cargo/bin`, or at `$HEADROOM_TOKSCALE`. A released app looks at `$HEADROOM_TOKSCALE` first, then its own bundled copy, then those places.

`scripts/bundle.sh` signs with your Apple Development identity when you have one, which keeps menu bar managers from hiding the app. If it stops with a message about Xcode, follow the two commands it prints.

## Releases

The owner publishes with `scripts/release.sh` from clean main. It builds Headroom, builds tokscale from the `integration/headroom` branch, puts tokscale inside the app, signs ad hoc, zips, and runs `gh release create` with the zip and a sha256 file. `--prerelease` works from any branch for testing.

## Test builds

`scripts/bundle.sh` only installs from a clean main that matches origin/main.
Anything else is refused, so a stale checkout can never wipe new features:

- `scripts/bundle.sh`: install, from clean main only.
- `scripts/bundle.sh --no-install`: build a "Headroom Dev" test copy that
  runs next to the installed app (own settings, cache, and menu bar slot).
- `scripts/bundle.sh --force-branch`: install from any branch or dirty
  tree. Deliberate use only.

## Develop

```bash
swift build        # debug build
swift test         # unit tests: date parsing, model names, burn-rate forecast
swift scripts/make-icon.swift && iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns
```

Environment switches: `HEADROOM_REDACT=1` hides project names, `HEADROOM_APPEARANCE=light|dark` forces the app's look, `HEADROOM_AUTOMATION=1` lets a script open the panel and step through it with distributed notifications named `dev.stevmolina.headroom.automation` (`open`, `tab:today`, `tab:sessions`, `session:0`, `back`, `close`), without touching the mouse.

## License

MIT
