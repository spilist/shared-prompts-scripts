-- ear_dictate.lua — voice dictation for Hammerspoon, backed by qwen-asr.
--
-- Records the mic, POSTs the clip to a qwen-asr endpoint, pastes the transcript
-- where your cursor is. The endpoint and (optional) API key are read from a
-- gitignored `.env` next to this file — see `.env.example`.
--
-- Backend (qwen-asr): the script speaks a tiny generic contract so you can put
-- whatever you like behind it:
--     POST <EAR_ENDPOINT>/dictate   multipart  audio=@clip.wav   ->   { "text": "..." }
--   * Self-hosted: run a small server that wraps a qwen-asr model (e.g.
--     Qwen3-ASR) and returns JSON `{ "text": "<transcript>" }`. Point
--     EAR_ENDPOINT at it.
--   * Hosted (DashScope qwen3-asr-flash): DashScope's API shape differs from
--     this simple multipart contract, so run a thin adapter that accepts the
--     upload above and forwards it to DashScope. Point EAR_ENDPOINT at the
--     adapter and put your DASHSCOPE key behind it.
-- An optional `context` form field (the selected repo's AGENTS.md/README) is
-- sent to bias the transcription; servers that don't use it can ignore it.
--
-- Hotkey: Cmd+Alt+\  (backslash)
--   * Press once               -> start recording immediately with the LAST selected
--                                 repo's context (or no context the first time), press
--                                 again to stop -> transcribe -> auto-paste.
--   * Press twice quickly (\ \) -> open a repo picker (fuzzy search by name, plus an
--                                 "(no context)" entry). After choosing, recording starts
--                                 and the repo's context doc is sent as `context`.
--   * 2-minute timeout auto-stops and transcribes.
--
-- Pipeline (record a full clip, then upload — the API takes a file, not a live
-- stream): native Swift recorder (AVAudioRecorder, default input -> 16 kHz mono
-- WAV) -> POST /dictate (multipart, optional Bearer) -> take `text` -> clipboard
-- -> Cmd+V.
--
-- The recorder is a tiny Swift binary (ear_recorder.swift) auto-compiled to
-- ~/.hammerspoon/ear_recorder. ffmpeg is deliberately NOT used: its avfoundation
-- input ignores SIGINT/SIGTERM and buffers audio until finalize, so on-demand
-- stop is unreliable. AVAudioRecorder stops on demand cleanly.
--
-- Install:
--   1. Save this file + ear_recorder.swift to ~/.hammerspoon/ and load it from
--      init.lua:  dofile(hs.configdir .. "/ear_dictate.lua")
--   2. Copy .env.example to .env (same folder) and set EAR_ENDPOINT (+ key).
--
-- Requirements:
--   * swiftc (Xcode Command Line Tools): /usr/bin/swiftc  (one-time compile)
--   * curl (system):                     /usr/bin/curl
--   * a reachable qwen-asr endpoint (EAR_ENDPOINT in .env)
--   * Hammerspoon needs **Microphone** permission (System Settings > Privacy &
--     Security > Microphone) plus Accessibility for the paste keystroke.
--
-- License: MIT.

local SCRIPT_DIR = (debug.getinfo(1, "S").source:sub(2)):match("^(.*)/[^/]+$") or "."
local HOME = os.getenv("HOME") or ""

local M = {}

-- ----- config -------------------------------------------------------------
M.endpoint = "http://127.0.0.1:8000" -- overridden by EAR_ENDPOINT in .env
M.dictatePath = "/dictate"
M.envPath = SCRIPT_DIR .. "/.env"
M.codesDir = HOME .. "/codes"
M.curlPath = "/usr/bin/curl"
M.swiftcPath = "/usr/bin/swiftc"
M.recorderSrc = SCRIPT_DIR .. "/ear_recorder.swift"
M.recorderBin = HOME .. "/.hammerspoon/ear_recorder"
M.recentPath = HOME .. "/.hammerspoon/ear_dictate_recent.json"
M.tmpDir = HOME .. "/.hammerspoon/ear_dictate_tmp" -- recordings (kept out of world-writable /tmp)
M.maxRecent = 5 -- recently-used repos pinned to the top of the picker (Cmd+1..5)
M.doubleTapWindow = 0.3 -- seconds to distinguish single Cmd+Alt+\ from a double-tap
M.maxSeconds = 120 -- auto-stop timeout (2 min)
M.minBytes = 8000 -- ~0.25 s of 16 kHz mono s16le; below this = "no speech"
-- Paste timing (replaces the old fixed 80ms-then-300ms sleeps). We poll for the
-- target app to actually be frontmost before sending Cmd+V (so a slow activation
-- can't paste into the previous window), then keep the transcript on the
-- clipboard for a short settle window before restoring — and restore only if we
-- are still the clipboard's last writer (see M.pasteText).
M.activateTimeoutSeconds = 1.0 -- max wait for targetApp to become frontmost
M.activatePollSeconds = 0.02 -- poll interval while waiting for focus
M.minPasteDelaySeconds = 0.08 -- min wait before the first Cmd+V even if already frontmost (focus settle)
M.pasteSettleSeconds = 0.3 -- keep transcript on clipboard this long after Cmd+V

-- ----- state --------------------------------------------------------------
M.recording = false
M.transcribing = false
M.pickerOpen = false
M.starting = false -- true between a record request and the recorder actually starting
M.pasting = false -- true from the moment a transcript paste starts until its clipboard restore completes
M.pasteTimers = {} -- one-shot timers from the paste/restore flow, stopped on restore + teardown
M.lastRepo = nil -- { name = "...", context = "/abs/AGENTS.md" } or nil for no context
M.recent = {} -- MRU list of { name, context }, most-recent first (persisted)
M.apiKey = nil
M.compiling = false
M._pendingCbs = {}
M.pendingStartTimer = nil
M.recordTask = nil
M.recordFile = nil
M.recordContextPath = nil
M.targetApp = nil
M.startedAt = nil
M.timeoutTimer = nil
M.elapsedTimer = nil

-- ----- config from .env ----------------------------------------------------
-- Reads EAR_ENDPOINT (optional base-URL override) and EAR_API_KEY (optional
-- bearer token) from the .env file next to this script. Hammerspoon does not
-- inherit your shell environment, so these live in a file, not real env vars.
function M.loadEnv()
  local f = io.open(M.envPath, "r")
  if not f then
    return nil
  end
  local key = nil
  for line in f:lines() do
    local ep = line:match("^%s*EAR_ENDPOINT%s*=%s*(.-)%s*$")
    if ep and ep ~= "" then
      ep = ep:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
      M.endpoint = (ep:gsub("/+$", "")) -- trim trailing slash(es)
    end
    local cd = line:match("^%s*EAR_CODES_DIR%s*=%s*(.-)%s*$")
    if cd and cd ~= "" then
      cd = cd:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
      if cd:sub(1, 1) == "~" then
        cd = HOME .. cd:sub(2)
      end
      M.codesDir = (cd:gsub("/+$", ""))
    end
    local v = line:match("^%s*EAR_API_KEY%s*=%s*(.-)%s*$")
    if v then
      v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
      if v ~= "" then
        key = v
      end
    end
  end
  f:close()
  M.apiKey = key
  return key
end

-- ----- recorder binary (compile-on-demand) --------------------------------
function M.binaryFresh()
  local b = hs.fs.attributes(M.recorderBin)
  if not b then
    return false
  end
  local s = hs.fs.attributes(M.recorderSrc)
  if s and s.modification and b.modification and s.modification > b.modification then
    return false -- source newer than binary -> recompile
  end
  return true
end

function M.ensureRecorderBinary(cb)
  if M.binaryFresh() then
    if cb then
      cb(true)
    end
    return
  end
  if cb then
    M._pendingCbs[#M._pendingCbs + 1] = cb
  end
  if M.compiling then
    return
  end
  M.compiling = true
  local function flush(ok)
    local cbs = M._pendingCbs
    M._pendingCbs = {}
    for _, c in ipairs(cbs) do
      c(ok)
    end
  end
  local t = hs.task.new(M.swiftcPath, function(code, _o, err)
    M.compiling = false
    local okc = (code == 0) and M.binaryFresh()
    if not okc then
      hs.alert.show("⚠️ 레코더 컴파일 실패 (swiftc): " .. tostring(err), 6)
    end
    flush(okc)
  end, { "-O", M.recorderSrc, "-o", M.recorderBin })
  if not t then
    M.compiling = false
    hs.alert.show("⚠️ swiftc 를 실행할 수 없습니다 (" .. M.swiftcPath .. ")", 4)
    flush(false)
    return
  end
  t:start()
end

-- ----- on-screen feedback (menubar + centered overlay) --------------------
function M.ensureCanvas()
  if M.canvas then
    return
  end
  local scr = hs.screen.mainScreen():frame()
  local w, h = 280, 120
  M.canvas = hs.canvas.new({
    x = scr.x + (scr.w - w) / 2,
    y = scr.y + scr.h - h - 90,
    w = w,
    h = h,
  })
  M.canvas:level(hs.canvas.windowLevels.overlay)
  M.canvas:behavior({ "canJoinAllSpaces", "stationary" })
  M.canvas[1] = {
    type = "rectangle",
    action = "fill",
    roundedRectRadii = { xRadius = 18, yRadius = 18 },
    fillColor = { red = 0, green = 0, blue = 0, alpha = 0.78 },
  }
  M.canvas[2] = {
    type = "text",
    text = "",
    textSize = 46,
    textAlignment = "center",
    frame = { x = "0%", y = "5%", w = "100%", h = "55%" },
  }
  M.canvas[3] = {
    type = "text",
    text = "",
    textColor = { white = 1.0 },
    textSize = 15,
    textAlignment = "center",
    frame = { x = "0%", y = "64%", w = "100%", h = "34%" },
  }
end

function M.showRecordingOverlay()
  M.ensureCanvas()
  M.canvas[2].text = "🎙️"
  M.canvas[3].text = "전사 중… (Cmd+Alt+\\ 로 종료)"
  M.canvas:show()
  if M.menubar then
    M.menubar:setTitle("🎙️")
  end
end

function M.showTranscribingOverlay()
  M.ensureCanvas()
  M.canvas[2].text = "⏳"
  M.canvas[3].text = "받아쓰는 중…"
  M.canvas:show()
  if M.menubar then
    M.menubar:setTitle("⏳")
  end
end

function M.setIdle()
  if M.canvas then
    M.canvas:hide()
  end
  if M.menubar then
    M.menubar:setTitle("")
  end
end

-- ----- timers -------------------------------------------------------------
function M.startTimers()
  M.timeoutTimer = hs.timer.doAfter(M.maxSeconds, function()
    hs.alert.show("⏱️ 2분 타임아웃 — 전사", 1.5)
    M.stopRecording()
  end)
  M.elapsedTimer = hs.timer.doEvery(1, function()
    if not M.recording or not M.startedAt then
      return
    end
    local el = math.floor(hs.timer.secondsSinceEpoch() - M.startedAt)
    local label = (M.lastRepo and M.lastRepo.name) or "컨텍스트 없음"
    if M.canvas then
      M.canvas[3].text = string.format("%ds · %s  (Cmd+Alt+\\ 로 종료)", el, label)
    end
    if M.menubar then
      M.menubar:setTitle(string.format("🎙️ %ds", el))
    end
  end)
end

function M.stopTimers()
  if M.timeoutTimer then
    M.timeoutTimer:stop()
    M.timeoutTimer = nil
  end
  if M.elapsedTimer then
    M.elapsedTimer:stop()
    M.elapsedTimer = nil
  end
end

-- ----- repo discovery (any git repo under ~/codes, nested included) -------
-- Indexed = every directory under ~/codes that holds a `.git` (repo root), at any
-- depth, so grouping folders like ~/codes/<org>/<repo> are searchable. A repo nested
-- inside another repo (vendored / third_party / submodule) is dropped. Only repos that
-- have a context doc (AGENTS.md / CLAUDE.md / README.md) are listed; context is taken
-- in that priority order (README.md is the fallback). Scanning runs async (find can
-- take ~1s) and the result is cached in M.repoChoices.
M.repoChoices = { { text = "(컨텍스트 없음)", subText = "컨텍스트 없이 전사 시작", empty = true } }

function M.choicesFromGitDirs(out)
  local roots = {}
  for line in ((out or "") .. "\n"):gmatch("(.-)\n") do
    local p = line:gsub("%s+$", "")
    if p ~= "" then
      local root = p:gsub("/%.git$", "")
      if root ~= "" then
        roots[#roots + 1] = root
      end
    end
  end
  table.sort(roots) -- ascending: a parent repo sorts before any repo nested under it
  local kept = {}
  for _, root in ipairs(roots) do
    local nested = false
    for _, k in ipairs(kept) do
      if root:sub(1, #k + 1) == k .. "/" then
        nested = true -- inside an already-kept repo -> vendored/submodule, skip
        break
      end
    end
    if not nested then
      kept[#kept + 1] = root
    end
  end

  local choices = { { text = "(컨텍스트 없음)", subText = "컨텍스트 없이 전사 시작", empty = true } }
  local prefix = M.codesDir .. "/"
  for _, root in ipairs(kept) do
    local rel = root
    if root:sub(1, #prefix) == prefix then
      rel = root:sub(#prefix + 1) -- show "org/repo" rather than the absolute path
    end
    local ctx = nil
    if hs.fs.attributes(root .. "/AGENTS.md") then
      ctx = root .. "/AGENTS.md"
    elseif hs.fs.attributes(root .. "/CLAUDE.md") then
      ctx = root .. "/CLAUDE.md"
    elseif hs.fs.attributes(root .. "/README.md") then
      ctx = root .. "/README.md"
    end
    if ctx then -- only list repos that have a context doc
      choices[#choices + 1] = {
        text = rel,
        subText = ctx:gsub("^" .. M.codesDir:gsub("([^%w])", "%%%1") .. "/", ""),
        context = ctx,
      }
    end
  end
  return choices
end

function M.scanReposAsync(cb)
  local args = {
    M.codesDir, "-maxdepth", "6",
    "(",
    "-name", "node_modules", "-o", "-name", ".venv", "-o", "-name", "venv",
    "-o", "-name", "vendor", "-o", "-name", ".build", "-o", "-name", "DerivedData",
    "-o", "-name", ".Trash",
    ")", "-prune",
    "-o", "-name", ".git", "-prune", "-print",
  }
  local t = hs.task.new("/usr/bin/find", function(_c, out, _e)
    M.repoChoices = M.choicesFromGitDirs(out or "")
    if cb then
      cb()
    end
  end, args)
  if t then
    t:start()
  elseif cb then
    cb()
  end
end

-- ----- recently-used ordering (MRU; persisted; Cmd+1..5 in the picker) -----
function M.loadRecent()
  local f = io.open(M.recentPath, "r")
  if not f then
    return
  end
  local raw = f:read("*a")
  f:close()
  local ok, data = pcall(hs.json.decode, raw or "")
  if ok and type(data) == "table" then
    local clean = {}
    for _, e in ipairs(data) do
      if type(e) == "table" and e.name then
        clean[#clean + 1] = { name = e.name, context = e.context }
      end
    end
    M.recent = clean
  end
end

function M.saveRecent()
  local f = io.open(M.recentPath, "w")
  if not f then
    return
  end
  f:write(hs.json.encode(M.recent))
  f:close()
end

function M.recordRecent(repo)
  if not repo or not repo.name then
    return
  end
  local list = { { name = repo.name, context = repo.context } }
  for _, e in ipairs(M.recent) do
    if e.name ~= repo.name and #list < M.maxRecent then
      list[#list + 1] = e
    end
  end
  M.recent = list
  M.saveRecent()
end

-- Picker order: recently-used repos first (so Cmd+1..N hit them), then the
-- "(컨텍스트 없음)" entry, then the rest (alphabetical, from the scan).
function M.orderedChoices()
  local empty, repos = nil, {}
  for _, c in ipairs(M.repoChoices) do
    if c.empty then
      empty = c
    else
      repos[#repos + 1] = c
    end
  end
  local byName = {}
  for _, c in ipairs(repos) do
    byName[c.text] = c
  end
  local ordered, used = {}, {}
  for _, r in ipairs(M.recent) do
    local c = byName[r.name]
    if c and not used[c] then
      ordered[#ordered + 1] = {
        text = c.text,
        subText = "🕘 최근 · " .. (c.subText or ""),
        context = c.context,
      }
      used[c] = true
    end
  end
  if empty then
    ordered[#ordered + 1] = empty
  end
  for _, c in ipairs(repos) do
    if not used[c] then
      ordered[#ordered + 1] = c
    end
  end
  return ordered
end

function M.openRepoPicker()
  M.pickerOpen = true
  local chooser
  chooser = hs.chooser.new(function(choice)
    M.pickerOpen = false
    M.chooser = nil
    if not choice then
      return -- dismissed (Esc) — do nothing
    end
    if choice.empty then
      M.lastRepo = nil
    else
      M.lastRepo = { name = choice.text, context = choice.context }
      M.recordRecent(M.lastRepo) -- bump to the top of the MRU list
    end
    M.startRecording()
  end)
  chooser:choices(M.orderedChoices()) -- instant: cached scan, recents pinned on top
  chooser:searchSubText(true)
  chooser:placeholderText("리포 선택 (예: my-project) — Enter / Cmd+1~5 로 전사 시작")
  M.chooser = chooser
  chooser:show()
  -- refresh in the background so the list is current (and fills a cold first open)
  M.scanReposAsync(function()
    if M.chooser then
      M.chooser:choices(M.orderedChoices())
    end
  end)
end

-- ----- recording ----------------------------------------------------------
function M.startRecording()
  M.loadEnv() -- refresh endpoint + (optional) key
  M.starting = true -- guards onHotkey against a second start during async compile
  M.ensureRecorderBinary(function(ok)
    if not ok then
      M.starting = false
      return
    end
    M.beginRecording()
  end)
end

function M.beginRecording()
  M.recordContextPath = M.lastRepo and M.lastRepo.context or nil
  if not hs.fs.attributes(M.tmpDir) then
    hs.fs.mkdir(M.tmpDir)
    if not hs.fs.attributes(M.tmpDir) then
      M.starting = false
      hs.alert.show("⚠️ 임시 폴더를 만들 수 없습니다: " .. M.tmpDir, 4)
      return
    end
  end
  M.recordFile = M.tmpDir .. string.format("/rec_%s.wav", tostring(hs.timer.absoluteTime()))

  -- arg2 = hard backstop in case the stop signal/timer never lands.
  local task = hs.task.new(M.recorderBin, M.onRecordDone, { M.recordFile, tostring(M.maxSeconds + 5) })
  if not task then
    M.starting = false
    hs.alert.show("⚠️ 레코더를 실행할 수 없습니다 (" .. M.recorderBin .. ")", 4)
    return
  end
  M.recordTask = task
  if not task:start() then
    M.recordTask = nil
    M.starting = false
    hs.alert.show("⚠️ 녹음을 시작하지 못했습니다", 4)
    return
  end

  M.recording = true
  M.starting = false
  M.startedAt = hs.timer.secondsSinceEpoch()
  M.showRecordingOverlay()
  M.startTimers()
  local label = (M.lastRepo and M.lastRepo.name) or "컨텍스트 없음"
  hs.alert.show("🎙️ 전사 시작 · " .. label, 1.0)
end

function M.stopRecording()
  if not M.recording then
    return
  end
  M.targetApp = hs.application.frontmostApplication() -- paste where the user is when stopping
  M.stopTimers()
  M.showTranscribingOverlay() -- immediate feedback while the recorder finalizes the WAV
  if M.recordTask and M.recordTask:isRunning() then
    M.recordTask:terminate() -- SIGTERM: the Swift recorder stops + finalizes the WAV, exits 0
  end
end

function M.onRecordDone(_exitCode, _stdout, stderr)
  M.recording = false
  M.recordTask = nil
  M.stopTimers()

  local file = M.recordFile
  local attr = file and hs.fs.attributes(file)
  local size = (attr and attr.size) or 0

  if size < M.minBytes then
    M.setIdle()
    if attr then
      os.remove(file)
    end
    local err = stderr or ""
    if err:lower():find("permission") or err:find("record%(%)") then
      hs.alert.show("🎙️ 마이크 접근 실패 — Hammerspoon 마이크 권한을 확인하세요", 5)
    else
      hs.alert.show("🛑 음성이 감지되지 않았습니다", 2)
    end
    return
  end

  local targetApp = M.targetApp or hs.application.frontmostApplication()
  M.targetApp = nil
  M.transcribe(file, M.recordContextPath, targetApp)
end

-- ----- transcription + paste ----------------------------------------------
function M.cleanupAfter(file)
  if file and hs.fs.attributes(file) then
    os.remove(file)
  end
end

function M.transcribe(file, contextPath, targetApp)
  M.transcribing = true
  M.showTranscribingOverlay()

  M.loadEnv() -- pick up the latest endpoint/key
  local key = M.apiKey

  -- All options (incl. the optional Bearer token) go through a curl config read
  -- from stdin, so the API key never appears in argv (`ps`) or on disk.
  local cfg = {
    'url = "' .. M.endpoint .. M.dictatePath .. '"',
    'request = "POST"',
    'form = "audio=@' .. file .. ';type=audio/wav"',
  }
  if key and key ~= "" then
    cfg[#cfg + 1] = 'header = "Authorization: Bearer ' .. key .. '"'
  end
  if contextPath and hs.fs.attributes(contextPath) then
    -- curl reads the field VALUE from the file (the "<" prefix) — keeps a big
    -- AGENTS.md out of argv.
    cfg[#cfg + 1] = 'form = "context=<' .. contextPath .. '"'
  end
  cfg[#cfg + 1] = "max-time = 90"
  cfg[#cfg + 1] = "silent"
  cfg[#cfg + 1] = "show-error"
  cfg[#cfg + 1] = 'write-out = "__EARHTTP__:%{http_code}"'
  local input = table.concat(cfg, "\n") .. "\n"

  local task = hs.task.new(M.curlPath, function(code, out, err)
    M.transcribing = false
    M.setIdle()
    M.cleanupAfter(file)

    if code ~= 0 then
      local msg = (err and err ~= "") and err or ("curl exit " .. tostring(code))
      hs.alert.show("⚠️ 업로드 실패: " .. msg, 4)
      return
    end

    out = out or ""
    local body, http = out, nil
    local idx = out:find("__EARHTTP__:", 1, true)
    if idx then
      body = out:sub(1, idx - 1)
      http = out:sub(idx + #"__EARHTTP__:"):match("%d+")
    end

    local ok, res = pcall(hs.json.decode, body)
    if not ok or type(res) ~= "table" then
      hs.alert.show("⚠️ 응답 파싱 실패 (HTTP " .. tostring(http) .. ")", 4)
      return
    end
    local text = res.text or res.transcript
    if not text or text == "" then
      hs.alert.show("⚠️ 전사 결과 없음 (HTTP " .. tostring(http) .. ")", 4)
      return
    end
    M.pasteText(text, targetApp)
  end, { "--config", "-" })

  if not task then
    M.transcribing = false
    M.setIdle()
    M.cleanupAfter(file)
    hs.alert.show("⚠️ curl 를 실행할 수 없습니다", 4)
    return
  end
  task:setInput(input)
  task:start()
end

function M.pasteText(text, targetApp)
  -- Busy until the restore completes: onHotkey / a second dictation must not
  -- interleave its own paste+restore with ours, which is what corrupted the
  -- clipboard or pasted into the wrong window with the old fixed sleeps.
  M.pasting = true
  M.pasteTimers = {} -- this paste's one-shot timers (poll / restore / safety net)

  local prev = hs.pasteboard.getContents()
  hs.pasteboard.setContents(text)
  local ourCount = hs.pasteboard.changeCount() -- changeCount of OUR write

  local function track(t)
    if t then M.pasteTimers[#M.pasteTimers + 1] = t end
    return t
  end

  local restored = false
  local function restore()
    if restored then return end
    restored = true
    -- Restore the user's previous clipboard only if WE are still its last writer
    -- (changeCount unchanged since our setContents). If the user copied something
    -- during the paste window the count moved, so we leave their newer content
    -- alone. NOTE: a Cmd+V is a read and does NOT bump changeCount, so this guard
    -- protects against concurrent *copies*, not against a slow app that has not
    -- yet consumed the paste — for that we rely on the pasteSettleSeconds window.
    if prev ~= nil and hs.pasteboard.changeCount() == ourCount then
      hs.pasteboard.setContents(prev)
    end
    M.pasting = false
    for _, t in ipairs(M.pasteTimers) do pcall(function() t:stop() end) end
    M.pasteTimers = {}
  end

  if targetApp then
    pcall(function() targetApp:activate() end)
  end

  -- Wait for the target app to actually be frontmost before pasting, bounded by a
  -- deadline, instead of a blind delay that loses the race on a slow app. The
  -- first attempt is delayed by minPasteDelaySeconds even when the app is already
  -- frontmost, so the focused text field has time to settle before the keystroke
  -- (the slack the old fixed 80ms gave the common already-frontmost case).
  local deadline = hs.timer.secondsSinceEpoch() + M.activateTimeoutSeconds
  local function pasteWhenReady()
    local ok, ready = pcall(function()
      if not targetApp then return true end
      local front = hs.application.frontmostApplication()
      if front and front:pid() == targetApp:pid() then return true end
      return hs.timer.secondsSinceEpoch() >= deadline
    end)
    -- If the readiness check itself errored (e.g. a dead targetApp object), keep
    -- waiting until the deadline rather than pasting immediately into whatever
    -- happens to be frontmost.
    if not ok then ready = hs.timer.secondsSinceEpoch() >= deadline end
    if not ready then
      track(hs.timer.doAfter(M.activatePollSeconds, pasteWhenReady))
      return
    end
    pcall(function() hs.eventtap.keyStroke({ "cmd" }, "v") end)
    track(hs.timer.doAfter(M.pasteSettleSeconds, restore))
  end
  track(hs.timer.doAfter(M.minPasteDelaySeconds, pasteWhenReady))

  -- Safety net: guarantee the clipboard is restored and M.pasting is cleared even
  -- if the poll/keystroke path throws, so a failure can never wedge dictation.
  track(hs.timer.doAfter(M.activateTimeoutSeconds + M.pasteSettleSeconds + 0.5, restore))
end

-- ----- hotkey dispatch ----------------------------------------------------
function M.onHotkey()
  if M.recording then
    M.stopRecording()
    return
  end
  if M.transcribing or M.pickerOpen or M.starting or M.pasting then
    return -- busy
  end
  -- Idle: a pending timer means this is the SECOND tap -> open the repo picker.
  if M.pendingStartTimer then
    M.pendingStartTimer:stop()
    M.pendingStartTimer = nil
    M.openRepoPicker()
  else
    M.pendingStartTimer = hs.timer.doAfter(M.doubleTapWindow, function()
      M.pendingStartTimer = nil
      M.startRecording()
    end)
  end
end

-- ----- init ---------------------------------------------------------------
function M.init()
  M.menubar = hs.menubar.new()
  if M.menubar then
    M.menubar:setTitle("")
    M.menubar:setTooltip("음성 전사 (Cmd+Alt+\\)")
    M.menubar:setMenu(function()
      return {
        {
          title = "마지막 리포: " .. ((M.lastRepo and M.lastRepo.name) or "컨텍스트 없음"),
          disabled = true,
        },
        { title = "-" },
        {
          title = "리포 선택…",
          fn = function()
            if not M.recording and not M.transcribing and not M.pickerOpen and not M.pasting then
              M.openRepoPicker()
            end
          end,
        },
      }
    end)
  end
  M.hotkey = hs.hotkey.bind({ "cmd", "alt" }, "\\", M.onHotkey)
  M.loadEnv()
  M.loadRecent() -- restore the MRU list across reloads/restarts
  if M.recent[1] then
    M.lastRepo = { name = M.recent[1].name, context = M.recent[1].context }
  end
  M.ensureRecorderBinary() -- precompile so the first dictation is instant
  M.scanReposAsync() -- warm the repo cache so the picker opens populated
  return M
end

-- Reload safety: tear down a previous instance (hotkey, menubar, timers, running
-- recorder) before this load initializes its own, so re-dofile / hs.reload does
-- not stack duplicate menubars/hotkeys or leak a running recorder + 1s timer.
function M.teardown()
  if M.hotkey then pcall(function() M.hotkey:delete() end); M.hotkey = nil end
  if M.menubar then pcall(function() M.menubar:delete() end); M.menubar = nil end
  M.stopTimers()
  if M.pendingStartTimer then pcall(function() M.pendingStartTimer:stop() end); M.pendingStartTimer = nil end
  if M.pasteTimers then
    for _, t in ipairs(M.pasteTimers) do pcall(function() t:stop() end) end
    M.pasteTimers = {}
  end
  M.pasting = false
  if M.recordTask and M.recordTask:isRunning() then pcall(function() M.recordTask:terminate() end) end
  if M.canvas then pcall(function() M.canvas:delete() end); M.canvas = nil end
end

if EarDictate and EarDictate.teardown then pcall(EarDictate.teardown) end
EarDictate = M -- keep alive (prevent GC of hotkey/menubar/timers/tasks)
M.init()

return M
