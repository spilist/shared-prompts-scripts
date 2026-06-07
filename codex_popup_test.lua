-- codex_popup_test.lua
-- Pure-function unit tests. Run inside Hammerspoon console:
--   dofile(hs.configdir .. "/codex_popup_test.lua")
-- Prints PASS/FAIL summary. Does not exercise codex, chooser, or pasteboard.
-- Standalone Lua (no Hammerspoon) is also supported for parser/text tests:
--   luajit codex_popup_test.lua
-- (codex_popup.lua itself requires Hammerspoon; this test file stubs `hs`
-- minimally so parser/text functions can be loaded for standalone runs.)

local function setupHsStub()
  if _G.hs then return end
  _G.hs = {
    json = {
      encode = function(t) return "<stub-json>" end,
      -- Minimal JSON decode just for tests that need it (codex error parsing).
      -- Real Hammerspoon uses hs.json which is full JSON.
      decode = function(s)
        if type(s) ~= "string" then return nil end
        -- naive: only the shape codex emits
        local message = s:match('"message"%s*:%s*"([^"]*)"')
        if message then
          return { error = { message = message } }
        end
        return nil
      end,
    },
    fs = {
      attributes = function() return nil end,
      mkdir = function() return true end,
    },
    timer = {
      secondsSinceEpoch = function() return 0 end,
      absoluteTime = function() return 0 end,
      doAfter = function() end,
    },
    pasteboard = {
      changeCount = function() return 0 end,
      getContents = function() return "" end,
      setContents = function() end,
      contentTypes = function() return {} end,
    },
    eventtap = {
      keyStroke = function() end,
      isSecureInputEnabled = function() return false end,
    },
    task = { new = function() return {} end },
    hotkey = { bind = function() return { delete = function() end } end },
    chooser = { new = function() return {} end },
    alert = { show = function() end },
    execute = function() return "" end,
  }
end

setupHsStub()

local SELF_DIR = (debug.getinfo(1, "S").source:sub(2)):match("^(.*)/[^/]+$") or "."
local ok, M = pcall(dofile, SELF_DIR .. "/codex_popup.lua")
if not ok then
  print("FAILED to load codex_popup.lua: " .. tostring(M))
  os.exit(1)
end

local tests = {}
local function test(name, fn) table.insert(tests, { name = name, fn = fn }) end

local function eq(a, b)
  if a == b then return true end
  return false, "expected " .. tostring(b) .. ", got " .. tostring(a)
end

local function deepEq(a, b)
  if type(a) ~= type(b) then return false, "type mismatch: " .. type(a) .. " vs " .. type(b) end
  if type(a) ~= "table" then return a == b, "value mismatch: " .. tostring(a) .. " vs " .. tostring(b) end
  for k, v in pairs(a) do
    local ok2, err = deepEq(v, b[k])
    if not ok2 then return false, "at key " .. tostring(k) .. ": " .. err end
  end
  for k, _ in pairs(b) do
    if a[k] == nil then return false, "missing key " .. tostring(k) end
  end
  return true
end

-- ---------------------------------------------------------------------------
-- trim / normalize / preview
-- ---------------------------------------------------------------------------

test("trim 양쪽 공백 제거", function()
  return eq(M.trim("  hello  "), "hello")
end)

test("trim 빈 문자열·nil 안전", function()
  return eq(M.trim(""), "") and eq(M.trim(nil), "")
end)

test("normalize CRLF → LF", function()
  return eq(M.normalize("a\r\nb\r\nc"), "a\nb\nc")
end)

test("normalize CR(only) → LF", function()
  return eq(M.normalize("a\rb"), "a\nb")
end)

test("normalize NUL 제거", function()
  return eq(M.normalize("a\0b"), "ab")
end)

test("previewText 줄바꿈 압축", function()
  return eq(M.previewText("hello\nworld", 100), "hello world")
end)

test("previewText 길이 컷오프", function()
  return eq(M.previewText("abcdefghijk", 5), "abcde…")
end)

-- ---------------------------------------------------------------------------
-- isValidAliasName
-- ---------------------------------------------------------------------------

test("alias 이름: 영문 OK", function()
  return eq(M.isValidAliasName("tr"), true)
end)

test("alias 이름: 한글 OK", function()
  return eq(M.isValidAliasName("번역"), true)
end)

test("alias 이름: 숫자·언더스코어·하이픈 OK", function()
  return eq(M.isValidAliasName("tr-ko_2"), true)
end)

test("alias 이름: 공백 거부", function()
  return eq(M.isValidAliasName("tr ja"), false)
end)

test("alias 이름: 파이프 거부", function()
  return eq(M.isValidAliasName("a|b"), false)
end)

test("alias 이름: 따옴표 거부", function()
  return eq(M.isValidAliasName('a"b'), false)
end)

test("alias 이름: 예약어 거부 (list)", function()
  return eq(M.isValidAliasName("list"), false)
end)

test("alias 이름: 예약어 거부 (model)", function()
  return eq(M.isValidAliasName("model"), false)
end)

test("alias 이름: 빈 문자열·nil 거부", function()
  return eq(M.isValidAliasName(""), false) and eq(M.isValidAliasName(nil), false)
end)

-- ---------------------------------------------------------------------------
-- isValidModelName (:model light validation)
-- ---------------------------------------------------------------------------

test("model 이름: gpt-5.5 OK", function()
  return eq(M.isValidModelName("gpt-5.5"), true)
end)

test("model 이름: o3 OK", function()
  return eq(M.isValidModelName("o3"), true)
end)

test("model 이름: gpt-4.1-mini OK", function()
  return eq(M.isValidModelName("gpt-4.1-mini"), true)
end)

test("model 이름: provider/model OK", function()
  return eq(M.isValidModelName("openrouter/anthropic/claude"), true)
end)

test("model 이름: 양쪽 공백은 트림 후 OK", function()
  return eq(M.isValidModelName("  gpt-5.5  "), true)
end)

test("model 이름: 내부 공백 거부", function()
  return eq(M.isValidModelName("gpt 5.5"), false)
end)

test("model 이름: 따옴표·셸 메타 거부", function()
  return eq(M.isValidModelName('gpt"; rm -rf'), false)
end)

test("model 이름: 빈 문자열·nil 거부", function()
  return eq(M.isValidModelName(""), false) and eq(M.isValidModelName(nil), false)
end)

test("model 이름: 과도한 길이 거부", function()
  return eq(M.isValidModelName(string.rep("a", 65)), false)
end)

-- ---------------------------------------------------------------------------
-- splitChain / parseChain
-- ---------------------------------------------------------------------------

test("splitChain 단일", function()
  local r = M.splitChain("translate this")
  return deepEq(r, { "translate this" })
end)

test("splitChain 2단계", function()
  local r = M.splitChain("a | b")
  return deepEq(r, { "a", "b" })
end)

test("splitChain 공백 없는 파이프", function()
  local r = M.splitChain("a|b")
  return deepEq(r, { "a", "b" })
end)

test("splitChain 3단계", function()
  local r = M.splitChain("a | b | c")
  return deepEq(r, { "a", "b", "c" })
end)

test("splitChain 이스케이프 \\|", function()
  local r = M.splitChain("rewrite a \\| b style")
  return deepEq(r, { "rewrite a | b style" })
end)

test("splitChain 이스케이프 + 분리 혼합", function()
  local r = M.splitChain("a \\| b | tr")
  return deepEq(r, { "a | b", "tr" })
end)

test("parseChain: 모두 ad-hoc (alias 없음)", function()
  local r = M.parseChain("foo | bar", {})
  return deepEq(r, {
    { type = "adhoc", prompt = "foo" },
    { type = "adhoc", prompt = "bar" },
  })
end)

test("parseChain: alias 매칭", function()
  local aliases = { tr = { prompt = "to ko" }, prfrd = { prompt = "fix typos" } }
  local r = M.parseChain("prfrd | tr", aliases)
  return deepEq(r, {
    { type = "alias", name = "prfrd", prompt = "fix typos" },
    { type = "alias", name = "tr", prompt = "to ko" },
  })
end)

test("parseChain: alias + ad-hoc 혼합", function()
  local aliases = { tr = { prompt = "to ko" } }
  local r = M.parseChain("summarize this | tr", aliases)
  return deepEq(r, {
    { type = "adhoc", prompt = "summarize this" },
    { type = "alias", name = "tr", prompt = "to ko" },
  })
end)

test("parseChain: 한국어 alias 매칭", function()
  local aliases = { ["번역"] = { prompt = "to ko" } }
  local r = M.parseChain("번역", aliases)
  return deepEq(r, { { type = "alias", name = "번역", prompt = "to ko" } })
end)

test("parseChain: 빈 segment skip", function()
  local r = M.parseChain("a ||  b", {})
  return deepEq(r, {
    { type = "adhoc", prompt = "a" },
    { type = "adhoc", prompt = "b" },
  })
end)

-- ---------------------------------------------------------------------------
-- parseSlashCommand
-- ---------------------------------------------------------------------------

test("slash: nil for non-colon", function()
  return eq(M.parseSlashCommand("hello"), nil)
end)

test("slash: :list", function()
  return deepEq(M.parseSlashCommand(":list"), { cmd = "list" })
end)

test("slash: :help", function()
  return deepEq(M.parseSlashCommand(":help"), { cmd = "help" })
end)

test("slash: :delete name", function()
  return deepEq(M.parseSlashCommand(":delete tr"), { cmd = "delete", name = "tr" })
end)

test("slash: :delete needs name", function()
  local r = M.parseSlashCommand(":delete")
  return r and r.error ~= nil
end)

test("slash: :model name", function()
  return deepEq(M.parseSlashCommand(":model gpt-5.5"), { cmd = "model", name = "gpt-5.5" })
end)

test("slash: :save name with quotes", function()
  local r = M.parseSlashCommand(':save tr "translate to korean"')
  return deepEq(r, { cmd = "save", name = "tr", prompt = "translate to korean" })
end)

test("slash: :save name without quotes", function()
  local r = M.parseSlashCommand(":save tr translate to korean")
  return deepEq(r, { cmd = "save", name = "tr", prompt = "translate to korean" })
end)

test("slash: :save with escaped quote in prompt", function()
  local r = M.parseSlashCommand(':save j "say \\"hi\\""')
  return deepEq(r, { cmd = "save", name = "j", prompt = 'say "hi"' })
end)

test("slash: :save needs prompt", function()
  local r = M.parseSlashCommand(":save tr")
  return r and r.error ~= nil
end)

test("slash: :svae typo gives unknown command error", function()
  local r = M.parseSlashCommand(":svae tr foo")
  return r and r.error and r.error:match("unknown command") ~= nil
end)

test("slash: 한국어 alias 이름 in :save", function()
  local r = M.parseSlashCommand(':save 번역 "to ko"')
  return deepEq(r, { cmd = "save", name = "번역", prompt = "to ko" })
end)

-- ---------------------------------------------------------------------------
-- restoreStrategy (clipboard snapshot/restore decision)
-- ---------------------------------------------------------------------------

test("restoreStrategy: 비텍스트 스냅샷 있으면 all (이미지/파일 보존)", function()
  local snap = { ["public.png"] = "\137PNG..." }
  return eq(M.restoreStrategy(snap, nil), "all")
end)

test("restoreStrategy: 텍스트 스냅샷도 all (writeAllData 경로)", function()
  local snap = { ["public.utf8-plain-text"] = "hello" }
  return eq(M.restoreStrategy(snap, "hello"), "all")
end)

test("restoreStrategy: 스냅샷 nil이고 텍스트만 있으면 text", function()
  return eq(M.restoreStrategy(nil, "hello"), "text")
end)

test("restoreStrategy: 빈 스냅샷 + 텍스트면 text (writeAllData 대상 없음)", function()
  return eq(M.restoreStrategy({}, "hello"), "text")
end)

test("restoreStrategy: 둘 다 없으면 noop (빈 클립보드)", function()
  return eq(M.restoreStrategy(nil, nil), "noop")
    and eq(M.restoreStrategy({}, nil), "noop")
end)

-- ---------------------------------------------------------------------------
-- formatCodexPrompt
-- ---------------------------------------------------------------------------

test("formatCodexPrompt: 모든 섹션 포함", function()
  local s = M.formatCodexPrompt("SYSTEM", "translate", "hello")
  return s:find("SYSTEM") and s:find("USER PROMPT:") and s:find("translate")
    and s:find("TEXT:") and s:find("hello") and true
end)

test("formatCodexPrompt: 빈 텍스트도 USER PROMPT/TEXT 토큰 보존", function()
  local s = M.formatCodexPrompt("SYS", "p", "")
  return s:find("USER PROMPT:") and s:find("TEXT:") and true
end)

-- ---------------------------------------------------------------------------
-- extractCodexError
-- ---------------------------------------------------------------------------

test("extractCodexError: nil/empty", function()
  return eq(M.extractCodexError(nil), nil) and eq(M.extractCodexError(""), nil)
end)

test("extractCodexError: JSON error.message 추출", function()
  local stderr = [[OpenAI Codex v0.129.0 (research preview)
--------
banner stuff
--------
user
test

ERROR: {"type":"error","status":400,"error":{"type":"invalid_request_error","message":"The 'gpt-5.3-spark' model is not supported when using Codex with a ChatGPT account."}}]]
  local msg = M.extractCodexError(stderr)
  return msg and msg:find("model is not supported") ~= nil
end)

test("extractCodexError: ERROR line without JSON", function()
  local stderr = "blah\nERROR: something bad happened\nblah"
  return eq(M.extractCodexError(stderr), "something bad happened")
end)

test("extractCodexError: no ERROR line falls back to tail", function()
  local stderr = "some other failure\nstack trace etc"
  local got = M.extractCodexError(stderr)
  return got and got:find("stack trace etc") ~= nil
end)

-- ---------------------------------------------------------------------------
-- run
-- ---------------------------------------------------------------------------

local passed, failed = 0, 0
local failures = {}
for _, t in ipairs(tests) do
  local ok2, err = t.fn()
  if ok2 then
    passed = passed + 1
  else
    failed = failed + 1
    table.insert(failures, { name = t.name, err = err or "(no detail)" })
  end
end

print(string.format("\n=== codex_popup tests: %d passed, %d failed ===", passed, failed))
for _, f in ipairs(failures) do
  print("  ✗ " .. f.name .. ": " .. f.err)
end

if failed > 0 and not _G.hs._is_real_hs then
  os.exit(1)
end
