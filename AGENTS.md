# Repository Instructions

This is a **public** repo where I share standalone macOS / Hammerspoon scripts
and one-off prompts. Golden rule: **code is public, personal config is not.**
Never commit real device names, Bluetooth addresses, API keys, internal
endpoints, or absolute `/Users/<name>/…` paths into tracked files.

## Layout

- Scripts live at the repo root, each a single public version with safe
  placeholder defaults — no second "private" copy to keep in sync. A script may
  have a sibling folder for its own config/data (e.g. `codex_popup/`).
- `prompts/` — shareable, mostly self-contained prompt templates (e.g. install
  prompts you paste into a local coding agent). One file per prompt.

## Public / private split (config)

- Per-user secrets and personal values live ONLY in gitignored files:
  - `.env` — secrets / endpoints (e.g. `EAR_API_KEY`, `EAR_ENDPOINT`).
    Template: `.env.example`.
  - `*.local.lua` — per-script personal config merged over the script's defaults
    (e.g. `iphone_proximity_lock.local.lua`). Template: `*.local.example.lua`.
- `.gitignore` enforces this (`.env`, `*.local.lua`). Before committing, confirm
  `git status` shows no personal values, e.g.
  `grep -rniE '/Users/[a-z]+|([0-9A-F]{2}:){5}' --exclude-dir=.git .`
- When a script needs a new personal value, add it as a config key with a
  placeholder default and read the real value from `.env` or a `*.local.lua`
  override. Do not hardcode it.

## Prompt-template wording

- In end-user prompt templates (e.g. under `prompts/`), refer to local coding
  agents as `Codex/Claude Code 같은 로컬 코딩 에이전트`.
- Do not use broader phrasing like `Codex/ChatGPT 같은 에이전트` unless the user
  explicitly asks for it.
- Preserve the user's wording preference when updating shared prompt files.

## Commits

- Commit every meaningful slice of work as its own commit — a bug fix, a feature
  slice, a doc update, a refactor each get their own commit with a message that
  explains the *why*, not just the *what*.
- Don't batch unrelated changes into one commit, and don't leave finished work
  uncommitted. If a change is reviewable on its own, it's its own commit.
