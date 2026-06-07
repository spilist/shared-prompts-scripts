# shared-prompts-scripts

Standalone macOS / [Hammerspoon](https://www.hammerspoon.org) scripts I run every
day, plus one-off **prompts** I share. Each script is self-contained — copy the
one you want into `~/.hammerspoon/` and load it from `init.lua`.

## Config convention: code is public, your config isn't

Every script ships with safe **placeholder defaults**. Your personal values
(device names, Bluetooth addresses, API keys, endpoints) live only in gitignored
files, so nothing personal ends up in version control:

| File | What goes in it | Template |
|---|---|---|
| `.env` | Secrets & endpoints (`EAR_API_KEY`, `EAR_ENDPOINT`) | `.env.example` |
| `*.local.lua` | Per-script overrides, merged over the script's defaults | `*.local.example.lua` |

Both patterns are in `.gitignore` (`.env`, `*.local.lua`). Copy a template,
fill it in, done.

## Scripts

### `iphone_proximity_lock.lua` — auto-lock when your iPhone walks away
Polls Bluetooth RSSI and locks the Mac when your iPhone has been "far" for the
last few samples. Includes two recovery layers for the (rare) case where
Hammerspoon's timers silently stall:

- **In-process heartbeat** — restarts the polling chain after sleep/wake.
- **External watchdog** — `hammerspoon_watchdog.sh` + `com.hammerspoon-watchdog.plist`
  (a LaunchAgent) restart Hammerspoon if its whole runloop freezes.

Setup: copy `iphone_proximity_lock.local.example.lua` →
`iphone_proximity_lock.local.lua` and set your iPhone name / Bluetooth address /
trusted Wi-Fi SSIDs. The trusted-Wi-Fi bypass needs **Location Services**
permission for Hammerspoon (macOS Sonoma+, System Settings → Privacy & Security →
Location Services) to read the current SSID — without it the bypass silently
won't engage and the Mac keeps locking at home. For a guided, agent-assisted
install (incl. the watchdog),
see **[`prompts/INSTALL_PROMPT_ko.md`](./prompts/INSTALL_PROMPT_ko.md)**.

### `posture_reminder.lua` — "sit up straight!" nudge
Pops a big card in the middle of your screen on a jittered interval (so your
brain doesn't tune it out) and plays a sound. Menubar item with a live
countdown, "remind me now", and pause/resume. Tune everything in `M.config`.

### `codex_popup.lua` — selection → Codex transform popup
`Cmd+Shift+\` on selected text → a small chooser → type a prompt, a saved alias,
or an `a | b | c` chain → sequential `codex exec` calls → result to clipboard.
Supports slash commands (`:save`, `:list`, `:model`, …). Needs the `codex` CLI on
your login-shell PATH. Pure-function unit tests: `luajit codex_popup_test.lua`.
Full docs: **[`CODEX_POPUP_README.md`](./CODEX_POPUP_README.md)**.

### `ear_dictate.lua` — voice dictation via qwen-asr
`Cmd+Alt+\` to record; press again to stop → transcribe → auto-paste. Uses a tiny
Swift recorder (`ear_recorder.swift`, auto-compiled) and POSTs the clip to a
**qwen-asr** endpoint. Configure it by copying `.env.example` → `~/.hammerspoon/.env`
(next to the installed script) and setting `EAR_ENDPOINT` (+ optional `EAR_API_KEY`).
Double-tap the hotkey to pick a repo whose context doc biases the transcription —
repos are scanned from `~/codes` (override with `EAR_CODES_DIR`).

Backend contract (bring your own qwen-asr):
`POST <EAR_ENDPOINT>/dictate` multipart `audio=@clip.wav` → JSON `{ "text": "…" }`.
Run a small self-hosted server wrapping a qwen-asr model, or a thin adapter in
front of a hosted one (e.g. DashScope `qwen3-asr-flash`).

## Prompts

One-off, mostly self-contained prompt templates live in [`prompts/`](./prompts) —
paste them into a local coding agent (Codex / Claude Code).

- **[`prompts/INSTALL_PROMPT_ko.md`](./prompts/INSTALL_PROMPT_ko.md)** — installs
  `iphone_proximity_lock.lua` (+ external watchdog) on this Mac, with guardrails,
  conservative defaults, and verification steps. (Korean.)

## Requirements

- macOS + [Hammerspoon](https://www.hammerspoon.org)
- Per script: `codex` CLI (codex_popup); `swiftc` + `curl` + Microphone &
  Accessibility permissions (ear_dictate)
- Recommended for `iphone_proximity_lock`:
  `defaults write org.hammerspoon.Hammerspoon NSAppSleepDisabled -bool YES`

## License

MIT — see [`LICENSE`](./LICENSE).
