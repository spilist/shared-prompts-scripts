-- codex_popup.lua
-- Selection-scoped Codex transform popup. Cmd+Shift+\ on selected text →
-- LEAP-style chooser → user types prompt or alias chain (`a | b | c`) or
-- slash command → codex exec sequential calls → result to clipboard.
--
-- Code lives here (repo); runtime data lives in ~/.hammerspoon/codex_popup/.
-- Loaded via `dofile` from ~/.hammerspoon/init.lua.

local SCRIPT_DIR = debug.getinfo(1, "S").source:sub(2):match("^(.*)/[^/]+$")
local CONFIG_PATH = SCRIPT_DIR .. "/codex_popup/config.lua"
local DATA_DIR = os.getenv("HOME") .. "/.hammerspoon/codex_popup"
local ALIASES_PATH = DATA_DIR .. "/aliases.json"
local HISTORY_PATH = DATA_DIR .. "/history.jsonl"
local OVERRIDES_PATH = DATA_DIR .. "/overrides.json"

local M = {}

-- ---------------------------------------------------------------------------
-- filesystem helpers
-- ---------------------------------------------------------------------------

local function ensureDir(path)
  if hs.fs.attributes(path) then return end
  local parent = path:match("^(.*)/[^/]+$")
  if parent and parent ~= "" then ensureDir(parent) end
  hs.fs.mkdir(path)
end

local function readFile(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

-- Read only the last `maxBytes` of a file, for tailing an append-only log without
-- loading the whole thing. Returns (chunk, partialFirstLine) where partialFirstLine
-- is true when we started mid-file (so the caller should drop the first fragment).
local function readFileTail(path, maxBytes)
  local f = io.open(path, "r")
  if not f then return nil, false end
  local size = f:seek("end") or 0
  local start = (size > maxBytes) and (size - maxBytes) or 0
  f:seek("set", start)
  local s = f:read("*a")
  f:close()
  return s, start > 0
end

local function writeFile(path, contents)
  ensureDir(path:match("^(.*)/[^/]+$"))
  local f, err = io.open(path, "w")
  if not f then return false, err end
  f:write(contents)
  f:close()
  return true
end

local function appendFile(path, contents)
  ensureDir(path:match("^(.*)/[^/]+$"))
  local f, err = io.open(path, "a")
  if not f then return false, err end
  f:write(contents)
  f:close()
  return true
end

local function readJSON(path, default)
  local raw = readFile(path)
  if not raw or raw == "" then return default end
  local ok, decoded = pcall(hs.json.decode, raw)
  if not ok or decoded == nil then return default end
  return decoded
end

local function writeJSON(path, value)
  return writeFile(path, hs.json.encode(value, true))
end

-- ---------------------------------------------------------------------------
-- config + overrides (loaded fresh each invocation)
-- ---------------------------------------------------------------------------

local function loadConfig()
  local ok, cfg = pcall(dofile, CONFIG_PATH)
  if not ok or type(cfg) ~= "table" then
    error("codex_popup: failed to load config at " .. CONFIG_PATH .. ": " .. tostring(cfg))
  end
  local overrides = readJSON(OVERRIDES_PATH, {})
  if type(overrides) == "table" then
    for k, v in pairs(overrides) do cfg[k] = v end
  end
  return cfg
end

-- ---------------------------------------------------------------------------
-- codex binary path (resolved once, cached)
-- ---------------------------------------------------------------------------

local CODEX_PATH = nil
local SHELL_PATH = nil

-- Resolve user env via hs.execute(cmd, true) which sources the interactive
-- login shell rc files (.zshrc + .zprofile + .zshenv). `io.popen("zsh -lc")`
-- alone is login-but-not-interactive, so it skips .zshrc — which is where
-- nvm/PNPM/etc. typically install their PATH entries.
local function resolveUserEnv()
  if CODEX_PATH and SHELL_PATH then return end
  local function probe(cmd)
    local out = hs.execute(cmd, true)
    if not out then return nil end
    return (out:gsub("%s+$", ""))
  end
  local p = probe("command -v codex")
  if p and p ~= "" then CODEX_PATH = p end
  -- Use printenv instead of `echo $PATH`: hs.execute's wrapper shell expands
  -- `$PATH` *before* the interactive zsh sees it, so `echo $PATH` returns the
  -- wrapper's minimal PATH, not the user's rc-loaded PATH.
  local path = probe("printenv PATH")
  if path and path ~= "" then SHELL_PATH = path end
end

local function resolveCodexPath()
  if not CODEX_PATH then resolveUserEnv() end
  return CODEX_PATH
end

local function getShellPath()
  if not SHELL_PATH then resolveUserEnv() end
  return SHELL_PATH or (os.getenv("PATH") or "")
end

local function codexEnv()
  return {
    HOME = os.getenv("HOME"),
    PATH = getShellPath(),
    CODEX_HOME = os.getenv("HOME") .. "/.codex",
    USER = os.getenv("USER") or "",
    LANG = os.getenv("LANG") or "en_US.UTF-8",
  }
end

-- ---------------------------------------------------------------------------
-- state (single-flight + tmp tracking)
-- ---------------------------------------------------------------------------

M.state = {
  inFlight = false,
  chooserOpen = false,
  currentTask = nil,
  tmpFiles = {},
}

local function trackTmp(path)
  M.state.tmpFiles[path] = true
end

local function untrackTmp(path)
  M.state.tmpFiles[path] = nil
  pcall(os.remove, path)
end

-- ---------------------------------------------------------------------------
-- text helpers
-- ---------------------------------------------------------------------------

local function trim(s)
  if not s then return "" end
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function normalize(s)
  if not s then return "" end
  return (s:gsub("\r\n", "\n"):gsub("\r", "\n"):gsub("%z", ""))
end

local function previewText(s, n)
  s = (s or ""):gsub("\n", " "):gsub("%s+", " ")
  s = trim(s)
  if #s > n then return s:sub(1, n) .. "…" end
  return s
end

-- ---------------------------------------------------------------------------
-- aliases (persisted in aliases.json)
-- ---------------------------------------------------------------------------

local RESERVED_ALIAS_NAMES = {
  save = true, list = true, delete = true, model = true, help = true,
}

local function loadAliases()
  local t = readJSON(ALIASES_PATH, {})
  if type(t) ~= "table" then return {} end
  return t
end

local function saveAliases(aliases)
  return writeJSON(ALIASES_PATH, aliases)
end

local function isValidAliasName(name)
  if type(name) ~= "string" or name == "" then return false end
  if RESERVED_ALIAS_NAMES[name] then return false end
  -- 공백·`|`·`"`·`\` 금지. 그 외(유니코드 포함) 허용.
  if name:find("[%s|\"\\]") then return false end
  return true
end

-- Light validity check for `:model <id>`. Codex model ids look like gpt-5.5, o3,
-- gpt-4.1-mini, or provider/model — letters, digits, and . _ - /. Reject
-- whitespace, quotes, and anything else that signals a typo or paste accident,
-- and cap the length, so a bad id is caught here instead of silently failing
-- every subsequent codex run.
local function isValidModelName(name)
  if type(name) ~= "string" then return false end
  name = trim(name)
  if name == "" or #name > 64 then return false end
  return name:match("^[%w._/-]+$") ~= nil
end

-- ---------------------------------------------------------------------------
-- history (append-only jsonl)
-- ---------------------------------------------------------------------------

local function appendHistory(entry)
  local line = hs.json.encode(entry) .. "\n"
  appendFile(HISTORY_PATH, line)
end

-- history.jsonl is append-only and read on every chooser keystroke, so reading
-- the whole file would jank the chooser as it grows. Tail-read a bounded window
-- instead: 64 KiB easily covers far more than `limit * 4` recent entries.
local HISTORY_TAIL_BYTES = 64 * 1024

local function readHistoryTail(limit)
  local raw, partialFirst = readFileTail(HISTORY_PATH, HISTORY_TAIL_BYTES)
  if not raw or raw == "" then return {} end
  local lines = {}
  for line in raw:gmatch("[^\n]+") do
    table.insert(lines, line)
  end
  -- If the tail started mid-file, the first line may be a truncated JSON fragment.
  if partialFirst and #lines > 0 then
    table.remove(lines, 1)
  end
  local out = {}
  for i = #lines, math.max(1, #lines - limit * 4), -1 do
    local ok, entry = pcall(hs.json.decode, lines[i])
    if ok and type(entry) == "table" then
      table.insert(out, entry)
    end
  end
  return out
end

local function recentQueries(limit)
  local entries = readHistoryTail(limit)
  local seen = {}
  local out = {}
  for _, e in ipairs(entries) do
    local q = e.query
    if type(q) == "string" and q ~= "" and not seen[q] and not q:match("^%s*:") then
      seen[q] = true
      table.insert(out, q)
      if #out >= limit then break end
    end
  end
  return out
end

-- ---------------------------------------------------------------------------
-- parser: chain + slash commands
-- ---------------------------------------------------------------------------

-- Split on literal `|` with `\|` escape support. Byte-level scan is UTF-8
-- safe because `|` (0x7C) and `\` (0x5C) are ASCII and cannot appear inside
-- a multi-byte UTF-8 sequence.
local function splitChain(query)
  query = query or ""
  local parts = {}
  local buf = {}
  local i = 1
  local n = #query
  while i <= n do
    local c = query:sub(i, i)
    if c == "\\" and query:sub(i + 1, i + 1) == "|" then
      table.insert(buf, "|")
      i = i + 2
    elseif c == "|" then
      table.insert(parts, table.concat(buf))
      buf = {}
      i = i + 1
    else
      table.insert(buf, c)
      i = i + 1
    end
  end
  table.insert(parts, table.concat(buf))
  local trimmed = {}
  for _, p in ipairs(parts) do
    table.insert(trimmed, trim(p))
  end
  -- drop trailing empty so "a |" still parses as one segment
  if #trimmed > 0 and trimmed[#trimmed] == "" then
    table.remove(trimmed)
  end
  return trimmed
end

local function parseChain(query, aliases)
  aliases = aliases or {}
  local tokens = splitChain(query or "")
  local steps = {}
  for _, tok in ipairs(tokens) do
    if tok == "" then
      -- skip empty segments (e.g. "a ||  b")
    elseif aliases[tok] then
      table.insert(steps, { type = "alias", name = tok, prompt = aliases[tok].prompt })
    else
      table.insert(steps, { type = "adhoc", prompt = tok })
    end
  end
  return steps
end

-- Parse `:save name "prompt with \"escaped\" quotes"`.
-- Returns parsed table or nil + error string.
local function parseQuotedString(s)
  -- s starts at the opening quote
  if s:sub(1, 1) ~= '"' then return nil, "expected opening quote" end
  local out = {}
  local i = 2
  while i <= #s do
    local c = s:sub(i, i)
    if c == "\\" and i < #s then
      local nxt = s:sub(i + 1, i + 1)
      if nxt == '"' or nxt == "\\" then
        table.insert(out, nxt)
        i = i + 2
      else
        table.insert(out, c)
        i = i + 1
      end
    elseif c == '"' then
      return table.concat(out), s:sub(i + 1)
    else
      table.insert(out, c)
      i = i + 1
    end
  end
  return nil, "unterminated string"
end

local KNOWN_SLASH = { save = true, list = true, delete = true, model = true, help = true }

local function parseSlashCommand(query)
  if type(query) ~= "string" then return nil end
  local trimmed = trim(query)
  if not trimmed:match("^:") then return nil end
  local body = trimmed:sub(2)
  local cmd, rest = body:match("^(%S+)%s*(.*)$")
  if not cmd then return { error = "empty command" } end
  if not KNOWN_SLASH[cmd] then
    return { error = "unknown command :" .. cmd }
  end
  if cmd == "list" or cmd == "help" then
    return { cmd = cmd }
  end
  if cmd == "delete" then
    local name = trim(rest)
    if name == "" then return { error = ":delete needs a name" } end
    return { cmd = "delete", name = name }
  end
  if cmd == "model" then
    local name = trim(rest)
    if name == "" then return { error = ":model needs a model id" } end
    return { cmd = "model", name = name }
  end
  if cmd == "save" then
    local name, after = rest:match("^(%S+)%s*(.*)$")
    if not name or name == "" then return { error = ":save needs a name and prompt" } end
    after = trim(after or "")
    local prompt
    if after:sub(1, 1) == '"' then
      local parsed, remainder = parseQuotedString(after)
      if not parsed then return { error = ":save: " .. tostring(remainder) } end
      prompt = parsed
    else
      prompt = after
    end
    if not prompt or prompt == "" then return { error = ":save needs a prompt body" } end
    return { cmd = "save", name = name, prompt = prompt }
  end
  return { error = "unhandled command :" .. cmd }
end

-- ---------------------------------------------------------------------------
-- prompt format
-- ---------------------------------------------------------------------------

local function formatCodexPrompt(systemPrompt, userPrompt, text)
  return systemPrompt
    .. "\n\nUSER PROMPT:\n" .. (userPrompt or "")
    .. "\n\nTEXT:\n" .. (text or "")
end

-- ---------------------------------------------------------------------------
-- selection capture (F3 신버전)
-- ---------------------------------------------------------------------------

local function pasteboardHasText(types)
  if not types then return false end
  for _, t in ipairs(types) do
    if t == "public.utf8-plain-text" or t == "public.plain-text" or t == "NSStringPboardType" then
      return true
    end
  end
  return false
end

-- Pure decision helper (testable without the GUI): given the captured all-UTI
-- pasteboard snapshot and the plain-text fallback, decide how to restore the
-- clipboard after the synthetic Cmd+C.
--   "all"  -> writeAllData(snapshot): a non-empty snapshot exists, so every
--             flavor (image / file URL / RTF / text) is restored, not just text.
--   "text" -> setContents(textFallback): no usable snapshot but text was present.
--   "noop" -> the clipboard was empty; restore nothing.
local function restoreStrategy(snapshot, textFallback)
  if type(snapshot) == "table" and next(snapshot) ~= nil then
    return "all"
  end
  if textFallback ~= nil then
    return "text"
  end
  return "noop"
end

-- callback receives (text, info). info = { captured = bool, secureInput = bool, restored = bool }
local function captureSelection(callback)
  local cfg = loadConfig()
  local pb = hs.pasteboard
  local origCount = pb.changeCount()
  local origContents = pb.getContents()
  local origTypes = pb.contentTypes() or {}
  -- Full all-UTI snapshot so a non-text clipboard (image / file URL / RTF) is
  -- preserved across the synthetic Cmd+C. The text-only setContents path below
  -- destroyed any such content on every invocation. readAllData may be absent or
  -- throw on older Hammerspoon builds, so guard it and fall back to text-only.
  local origData = nil
  do
    local ok, data = pcall(function() return pb.readAllData() end)
    if ok and type(data) == "table" then origData = data end
  end

  local function restore()
    if restoreStrategy(origData, origContents) == "all" then
      -- writeAllData returns a boolean: pcall guards a throw, `result` guards a
      -- silent false (write rejected, e.g. an unrepresentable/promised flavor).
      -- Either way fall through to the text-only restore below so we never leave
      -- the captured selection sitting on the clipboard. writeAllData replaces
      -- (clears then writes) the pasteboard, so a success wipes the Cmd+C text.
      local ok, result = pcall(function() return pb.writeAllData(origData) end)
      if ok and result then return end
    end
    if origContents ~= nil then pb.setContents(origContents) end
  end

  hs.eventtap.keyStroke({ "cmd" }, "c")

  local pollEvery = (cfg.capturePollIntervalMs or 10) / 1000.0
  local deadline = hs.timer.secondsSinceEpoch() + (cfg.captureTimeoutMs or 300) / 1000.0

  local function poll()
    if pb.changeCount() ~= origCount then
      local types = pb.contentTypes() or {}
      if pasteboardHasText(types) then
        local raw = pb.getContents() or ""
        local text = normalize(raw)
        restore() -- restore original; we keep text in memory for codex
        callback(text, { captured = true })
        return
      else
        restore()
        callback("", { captured = false, nonText = true })
        return
      end
    end
    if hs.timer.secondsSinceEpoch() >= deadline then
      local secure = false
      if hs.eventtap.isSecureInputEnabled then
        local ok, val = pcall(hs.eventtap.isSecureInputEnabled)
        if ok then secure = val end
      end
      restore()
      callback("", { captured = false, secureInput = secure })
      return
    end
    hs.timer.doAfter(pollEvery, poll)
  end

  hs.timer.doAfter(pollEvery, poll)
end

-- ---------------------------------------------------------------------------
-- codex invocation (single step)
-- ---------------------------------------------------------------------------

local function tmpPath(prefix)
  local stamp = tostring(hs.timer.absoluteTime()) .. "-" .. tostring(math.random(1, 1e9))
  return DATA_DIR .. "/tmp/codex_popup-" .. (prefix or "out") .. "-" .. stamp
end

-- Pull a human-readable error out of codex stderr. Codex prints a session
-- banner then (on failure) one or more `ERROR: {...json...}` lines. Prefer
-- the JSON's error.message; else the last ERROR line; else the trimmed tail.
local function extractCodexError(stderr)
  if not stderr or stderr == "" then return nil end
  local lastError = nil
  for line in stderr:gmatch("[^\n]+") do
    local rest = line:match("^ERROR:%s*(.+)$")
    if rest then lastError = rest end
  end
  if lastError then
    local ok, decoded = pcall(hs.json.decode, lastError)
    if ok and type(decoded) == "table" then
      if type(decoded.error) == "table" and type(decoded.error.message) == "string" then
        return decoded.error.message
      end
      if type(decoded.message) == "string" then return decoded.message end
    end
    return lastError
  end
  local t = trim(stderr)
  if #t > 240 then return t:sub(-240) end
  return t
end

local function runCodex(prompt, text, callback)
  local cfg = loadConfig()
  local codex = resolveCodexPath()
  if not codex then
    return callback(nil, "codex 바이너리를 찾지 못했습니다 (zsh 로그인 셸 PATH 확인)")
  end

  local outFile = tmpPath("last")
  trackTmp(outFile)

  local args = {}
  for _, a in ipairs(cfg.codexFlags or {}) do table.insert(args, a) end
  table.insert(args, "--model")
  table.insert(args, cfg.model)
  table.insert(args, "--output-last-message")
  table.insert(args, outFile)
  table.insert(args, "-")

  local stdinPayload = formatCodexPrompt(cfg.systemPrompt, prompt, text)

  local started = hs.timer.secondsSinceEpoch()
  -- done/timeoutTimer guarantee `callback` fires exactly once. Without this, a
  -- codex process that fails to launch or never exits (hang) would leave the
  -- popup wedged with state.inFlight = true until a manual reload.
  local done = false
  local timeoutTimer = nil
  local task

  local function finish(result, err, elapsed)
    if done then return end
    done = true
    if timeoutTimer then pcall(function() timeoutTimer:stop() end); timeoutTimer = nil end
    M.state.currentTask = nil
    untrackTmp(outFile)
    callback(result, err, elapsed)
  end

  task = hs.task.new(codex, function(exitCode, _stdout, stderr)
    local elapsed = hs.timer.secondsSinceEpoch() - started
    if exitCode ~= 0 then
      finish(nil, extractCodexError(stderr) or ("codex exit " .. tostring(exitCode)), elapsed)
      return
    end
    local result = trim(readFile(outFile) or "")
    if result == "" then
      finish(nil, "codex 응답이 비어 있습니다", elapsed)
      return
    end
    finish(result, nil, elapsed)
  end, args)

  task:setEnvironment(codexEnv())
  task:setInput(stdinPayload)
  M.state.currentTask = task
  if not task:start() then
    return finish(nil, "codex 실행 실패 (task:start)", 0)
  end
  task:closeInput()

  timeoutTimer = hs.timer.doAfter(cfg.taskTimeoutSeconds or 180, function()
    if done then return end
    pcall(function() task:terminate() end)
    finish(nil, "codex 응답 시간 초과", hs.timer.secondsSinceEpoch() - started)
  end)
end

-- ---------------------------------------------------------------------------
-- chain runner (sequential)
-- ---------------------------------------------------------------------------

local function runChain(steps, initialText, callback)
  local idx = 1
  local current = initialText or ""
  local totalElapsed = 0
  local function step()
    if idx > #steps then
      callback(current, nil, totalElapsed)
      return
    end
    local s = steps[idx]
    runCodex(s.prompt, current, function(out, err, elapsed)
      totalElapsed = totalElapsed + (elapsed or 0)
      if err then
        callback(nil, "step " .. idx .. " (" .. (s.type == "alias" and s.name or "ad-hoc") .. "): " .. err, totalElapsed)
        return
      end
      current = out
      idx = idx + 1
      step()
    end)
  end
  step()
end

-- ---------------------------------------------------------------------------
-- alert helpers
-- ---------------------------------------------------------------------------

local function alertSuccess(elapsed)
  local cfg = loadConfig()
  local ms = (elapsed or 0) * 1000
  if ms < (cfg.silentSuccessUnderMs or 1500) then return end
  hs.alert.show(string.format("✓ %.1fs", elapsed), 0.8)
end

local function alertError(msg)
  hs.alert.show("✗ " .. (msg or "error"), 4)
end

local function alertInfo(msg, dur)
  hs.alert.show(msg, dur or 1.5)
end

-- ---------------------------------------------------------------------------
-- slash command handlers
-- ---------------------------------------------------------------------------

local function handleSlashCommand(parsed)
  if parsed.error then
    alertError(parsed.error)
    return
  end
  if parsed.cmd == "save" then
    if not isValidAliasName(parsed.name) then
      alertError("alias 이름이 유효하지 않거나 예약어입니다: " .. tostring(parsed.name))
      return
    end
    local aliases = loadAliases()
    aliases[parsed.name] = {
      prompt = parsed.prompt,
      createdAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      useCount = (aliases[parsed.name] and aliases[parsed.name].useCount) or 0,
    }
    saveAliases(aliases)
    alertInfo("✓ alias '" .. parsed.name .. "' 저장됨", 1.5)
    return
  end
  if parsed.cmd == "delete" then
    local aliases = loadAliases()
    if not aliases[parsed.name] then
      alertError("alias '" .. parsed.name .. "' 없음")
      return
    end
    aliases[parsed.name] = nil
    saveAliases(aliases)
    alertInfo("✓ alias '" .. parsed.name .. "' 삭제됨", 1.5)
    return
  end
  if parsed.cmd == "list" then
    local aliases = loadAliases()
    local names = {}
    for name, _ in pairs(aliases) do table.insert(names, name) end
    table.sort(names)
    if #names == 0 then
      alertInfo("alias 없음", 2)
      return
    end
    local lines = { "Aliases:" }
    for _, n in ipairs(names) do
      local p = aliases[n].prompt or ""
      table.insert(lines, "  " .. n .. " — " .. previewText(p, 60))
    end
    alertInfo(table.concat(lines, "\n"), 6)
    return
  end
  if parsed.cmd == "model" then
    if not isValidModelName(parsed.name) then
      alertError("모델 id 가 유효하지 않습니다: " .. tostring(parsed.name))
      return
    end
    local overrides = readJSON(OVERRIDES_PATH, {}) or {}
    overrides.model = parsed.name
    writeJSON(OVERRIDES_PATH, overrides)
    alertInfo("✓ 모델 = " .. parsed.name, 2)
    return
  end
  if parsed.cmd == "help" then
    alertInfo([[
:save <name> "<prompt>"  alias 저장
:list                    alias 목록
:delete <name>           alias 삭제
:model <id>              모델 변경 (overrides.json)
a | b | c                alias chain (순차)
\|                       리터럴 파이프 이스케이프]], 6)
    return
  end
end

-- ---------------------------------------------------------------------------
-- chooser
-- ---------------------------------------------------------------------------

-- selectionRef is a single-element table {text, info, ready} so the chooser
-- closure can observe capture completion without re-creating the chooser.
local function buildChoices(query, aliases, selectionRef)
  query = query or ""
  local choices = {}

  -- 1. slash-command preview
  if query:match("^%s*:") then
    local parsed = parseSlashCommand(query)
    if parsed and parsed.error then
      table.insert(choices, {
        text = "✗ " .. parsed.error,
        subText = ":help 로 사용법 확인",
        kind = "slash-error",
      })
    elseif parsed then
      local subText = ""
      if parsed.cmd == "save" then
        subText = "alias '" .. parsed.name .. "' = " .. previewText(parsed.prompt, 60)
      elseif parsed.cmd == "delete" then
        subText = "alias '" .. parsed.name .. "' 삭제"
      elseif parsed.cmd == "model" then
        subText = "모델 = " .. parsed.name
      elseif parsed.cmd == "list" then
        subText = "alias 목록 표시"
      elseif parsed.cmd == "help" then
        subText = "도움말 표시"
      end
      table.insert(choices, {
        text = "▸ :" .. parsed.cmd,
        subText = subText,
        kind = "slash",
        slash = parsed,
      })
    else
      table.insert(choices, {
        text = "✗ 슬래시 커맨드 파싱 실패",
        subText = ":help",
        kind = "slash-error",
      })
    end
    return choices
  end

  -- 2. exact-match alias precedence
  local exact = aliases[query and trim(query) or ""]
  if exact and trim(query) ~= "" then
    table.insert(choices, {
      -- Embed the raw (untruncated, untrimmed) query in `text`: the chooser's
      -- built-in filter matches the typed query against this string, so a query
      -- with surrounding whitespace must still contain it verbatim or the row is
      -- dropped — and since this is the only run row when an exact alias matches,
      -- a dropped row means Enter does nothing. We still run trim(query).
      text = "▸ " .. query,
      subText = previewText(exact.prompt, 80),
      kind = "run",
      query = trim(query),
    })
  end

  -- 3. synthetic ad-hoc row (only when query non-empty AND not an exact alias)
  if trim(query) ~= "" and not (exact and trim(query) ~= "") then
    table.insert(choices, {
      -- The chooser's built-in substring filter matches the typed query against
      -- this `text`. previewText truncates (>80 chars) and collapses whitespace /
      -- newlines, so a long or whitespace-containing prompt would no longer
      -- contain the raw query verbatim and the filter would silently drop this
      -- row, leaving Enter with nothing to run. Embed the untruncated raw query
      -- so the filter can never drop it (the chooser still visually truncates).
      text = "▸ Run: " .. query,
      subText = "ad-hoc 또는 chain",
      kind = "run",
      query = query,
    })
  end

  -- 4. selection preview (information row, not selectable to run by itself)
  local ref = selectionRef or {}
  local selPreview
  if ref.ready then
    if ref.info and ref.info.secureInput then
      selPreview = "✗ secure input — selection 캡처 실패"
    elseif ref.info and ref.info.nonText then
      selPreview = "✗ 클립보드가 텍스트 아님"
    elseif ref.text == "" then
      selPreview = "선택 없음 (빈 입력으로 진행)"
    else
      selPreview = "선택: " .. previewText(ref.text, 80)
    end
  else
    selPreview = "선택 캡처 중…"
  end
  table.insert(choices, {
    text = "—— " .. selPreview,
    subText = "",
    kind = "info",
  })

  -- 5. aliases section
  local aliasNames = {}
  for name, _ in pairs(aliases) do
    if name ~= trim(query) then table.insert(aliasNames, name) end
  end
  table.sort(aliasNames)
  if #aliasNames > 0 then
    table.insert(choices, { text = "── Aliases ──", subText = "", kind = "header" })
    for _, name in ipairs(aliasNames) do
      table.insert(choices, {
        text = name,
        subText = previewText(aliases[name].prompt, 80),
        kind = "alias",
        query = name,
      })
    end
  end

  -- 6. recent section
  local cfg = loadConfig()
  local recent = recentQueries(cfg.recentLimit or 10)
  if #recent > 0 then
    table.insert(choices, { text = "── Recent ──", subText = "", kind = "header" })
    for _, q in ipairs(recent) do
      table.insert(choices, {
        text = q,
        subText = "",
        kind = "recent",
        query = q,
      })
    end
  end

  return choices
end

-- ---------------------------------------------------------------------------
-- main flow
-- ---------------------------------------------------------------------------

local function executeQuery(query, selectionRef)
  query = trim(query or "")
  if query == "" then return end

  -- slash command: handle directly, no codex
  if query:match("^:") then
    local parsed = parseSlashCommand(query)
    if not parsed then
      alertError("슬래시 커맨드 파싱 실패")
      return
    end
    handleSlashCommand(parsed)
    return
  end

  local aliases = loadAliases()
  local steps = parseChain(query, aliases)
  if #steps == 0 then
    alertError("실행할 단계가 없습니다")
    return
  end
  if M.state.inFlight then
    alertError("이미 실행 중입니다")
    return
  end
  M.state.inFlight = true

  local inputText = selectionRef.text or ""

  runChain(steps, inputText, function(out, err, elapsed)
    M.state.inFlight = false
    local entry = {
      ts = os.date("!%Y-%m-%dT%H:%M:%SZ"),
      query = query,
      steps = (function()
        local r = {}
        for _, s in ipairs(steps) do
          table.insert(r, { type = s.type, name = s.name })
        end
        return r
      end)(),
      selectionPreview = previewText(inputText, 120),
      elapsedMs = math.floor((elapsed or 0) * 1000),
      ok = (err == nil),
    }
    if err then
      entry.error = err
      appendHistory(entry)
      alertError(err)
      return
    end
    hs.pasteboard.setContents(out)
    local aliases2 = loadAliases()
    local dirty = false
    for _, s in ipairs(steps) do
      if s.type == "alias" and aliases2[s.name] then
        aliases2[s.name].useCount = (aliases2[s.name].useCount or 0) + 1
        aliases2[s.name].lastUsedAt = entry.ts
        dirty = true
      end
    end
    if dirty then saveAliases(aliases2) end
    appendHistory(entry)
    alertSuccess(elapsed)
  end)
end

local function openPopup()
  if M.state.inFlight then
    alertError("이미 실행 중입니다")
    return
  end
  -- Block a second popup while a chooser is already open (capture is async, so a
  -- fast second hotkey press would otherwise stack two choosers).
  if M.state.chooserOpen then return end
  M.state.chooserOpen = true

  -- Capture FIRST while the source app still has focus. Showing the chooser
  -- earlier steals focus and the synthesized Cmd+C never reaches the source.
  captureSelection(function(text, info)
    local selectionRef = { text = text or "", info = info or {}, ready = true }

    local chooser
    chooser = hs.chooser.new(function(choice)
      M.state.chooserOpen = false
      if not choice then return end -- canceled
      if choice.kind == "header" or choice.kind == "info" or choice.kind == "slash-error" then
        return
      end
      local q = choice.query or chooser:query() or ""
      executeQuery(q, selectionRef)
    end)

    chooser:placeholderText("prompt 또는 alias | chain  /  :help")
    chooser:searchSubText(false)
    chooser:rows(10)

    chooser:choices(function()
      local aliases = loadAliases()
      return buildChoices(chooser:query() or "", aliases, selectionRef)
    end)

    chooser:queryChangedCallback(function()
      chooser:refreshChoicesCallback()
    end)

    chooser:show()
  end)
end

-- ---------------------------------------------------------------------------
-- hotkey + shutdown
-- ---------------------------------------------------------------------------

local function bindHotkey()
  local cfg = loadConfig()
  -- On reload, M is a fresh table so M.hotkey is nil; delete the PREVIOUS load's
  -- hotkey (held on the persisted _G.codex_popup) so it does not stay bound.
  if _G.codex_popup and _G.codex_popup.hotkey then
    pcall(function() _G.codex_popup.hotkey:delete() end)
  end
  if M.hotkey then M.hotkey:delete() end
  M.hotkey = hs.hotkey.bind(cfg.hotkey.mods, cfg.hotkey.key, openPopup)
end

local function cleanupOnShutdown()
  if M.state.currentTask and M.state.currentTask:isRunning() then
    pcall(function() M.state.currentTask:terminate() end)
  end
  for path, _ in pairs(M.state.tmpFiles) do
    pcall(os.remove, path)
  end
end

-- Install the shutdown hook once; later reloads just update the cleanup target,
-- so the callback chain does not grow one closure per reload.
_G.__codexPopupCleanup = cleanupOnShutdown
if not _G.__codexPopupShutdownInstalled then
  local prevShutdown = hs.shutdownCallback
  hs.shutdownCallback = function()
    if _G.__codexPopupCleanup then pcall(_G.__codexPopupCleanup) end
    if type(prevShutdown) == "function" then prevShutdown() end
  end
  _G.__codexPopupShutdownInstalled = true
end

ensureDir(DATA_DIR)
ensureDir(DATA_DIR .. "/tmp") -- codex output temp files live here, not world-writable /tmp
math.randomseed(hs.timer.absoluteTime())
resolveCodexPath()
bindHotkey()

-- ---------------------------------------------------------------------------
-- testable API surface
-- ---------------------------------------------------------------------------

M.parseChain = parseChain
M.parseSlashCommand = parseSlashCommand
M.formatCodexPrompt = formatCodexPrompt
M.isValidAliasName = isValidAliasName
M.isValidModelName = isValidModelName
M.splitChain = splitChain
M.normalize = normalize
M.previewText = previewText
M.trim = trim
M.restoreStrategy = restoreStrategy
M.extractCodexError = extractCodexError
M.openPopup = openPopup
M.loadConfig = loadConfig
M.loadAliases = loadAliases
M.recentQueries = recentQueries
M.buildChoices = buildChoices
M._SCRIPT_DIR = SCRIPT_DIR
M._CONFIG_PATH = CONFIG_PATH
M._DATA_DIR = DATA_DIR

_G.codex_popup = M
return M
