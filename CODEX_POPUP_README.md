# codex_popup

Hammerspoon으로 macOS 어디서나 선택된 텍스트에 Codex 변환을 적용하는 LEAP-style 팝업.

## 흐름

1. 텍스트 선택 → `Cmd+Shift+\`
2. 작은 팝업이 뜨고 자유 텍스트 프롬프트, alias, 또는 `a | b | c` chain을 입력
3. 내부적으로 `Cmd+C`로 selection 캡처 → 각 단계별 `codex exec --ephemeral` 순차 호출
4. 최종 결과가 **클립보드**로. `Cmd+V`로 붙여넣기.

Selection 캡처 직전 클립보드는 자동 스냅샷 후 복원되므로, 변환 *결과*만 클립보드에 남고 변환 *전* 클립보드는 (Cmd+C로 인해 잠시 바뀌었다가) 캡처 직후 복원됨.

## 설치

1. `codex_popup.lua`와 `codex_popup/` 폴더를 `~/.hammerspoon/`에 저장합니다.
2. `~/.hammerspoon/init.lua`에 아래 줄을 추가합니다:

```lua
dofile(hs.configdir .. "/codex_popup.lua")
```

3. `hs.reload()` (Hammerspoon 메뉴바 → Reload Config) 또는 Hammerspoon 재시작.

요구사항:
- macOS + Hammerspoon
- `codex` CLI가 사용자 zsh 로그인 셸의 PATH에 있어야 함 (`command -v codex`로 확인)
- 사용자가 Codex에 로그인된 상태여야 함

## 사용

**ad-hoc 프롬프트**
```
Translate this to Korean
```
즉시 codex 호출 → 결과 클립보드.

**alias 저장**
```
:save tr "이 텍스트를 자연스러운 한국어로 번역해줘"
:save prfrd "오타와 어색한 표현을 자연스럽게 다듬어줘"
:save sum "세 문장으로 요약해줘"
```

**alias 사용**
```
tr
```

**chain (순차)**
```
prfrd | tr
```
→ 1단계: 오타 잡기 → 2단계: 그 결과를 번역.

**섞어쓰기**
```
summarize bullets | tr
```
첫 단계는 ad-hoc, 두 번째는 alias.

**리터럴 `|` 입력**
```
rewrite this as a \| b style bullet
```
`\|`로 이스케이프.

**슬래시 커맨드** (팝업에서 `:`로 시작)
| 커맨드 | 동작 |
|---|---|
| `:save <name> "<prompt>"` | alias 저장 (이름은 공백·`\|`·`"`·`\` 금지, 한글 OK) |
| `:list` | alias 목록 |
| `:delete <name>` | alias 삭제 |
| `:model <id>` | 모델을 런타임 override (overrides.json) |
| `:help` | 도움말 |

예약어 (alias 이름 불가): `save`, `list`, `delete`, `model`, `help`.

## 모델 변경

> 참고: 기본 모델 `gpt-5.3-codex-spark`는 ChatGPT Pro **OAuth 로그인**에서 동작합니다.
> **API key** 경로에서는 spark가 미지원이라 모델 거부 에러(아래 "에러" 표의 `✗ step N`)가
>납니다. 그 경우 `gpt-5.3-codex` 또는 `gpt-5.2-codex`로 바꾸세요.

두 가지 방법:

1. **런타임**: 팝업에서 `:model gpt-5.5` → `~/.hammerspoon/codex_popup/overrides.json`에 저장. 다음 호출부터 즉시 반영.
2. **영구 기본값**: `codex_popup/config.lua`의 `model = "..."` 한 줄 수정. `hs.reload()`.

오버라이드를 지우려면 `overrides.json`에서 model 키 삭제 또는 파일 삭제.

## 핫키 변경

`codex_popup/config.lua`에서:
```lua
hotkey = { mods = { "cmd", "shift" }, key = "\\" },
```
→ 원하는 조합으로. `hs.reload()`.

## 파일 위치

| 파일 | 역할 |
|---|---|
| `codex_popup.lua` | 모듈 본체 |
| `codex_popup/config.lua` | 사용자 편집 가능 기본값 |
| `codex_popup_test.lua` | pure-function 단위 테스트 (`luajit codex_popup_test.lua`) |
| `~/.hammerspoon/codex_popup/aliases.json` | alias 영속 |
| `~/.hammerspoon/codex_popup/history.jsonl` | 호출 로그 (append-only) |
| `~/.hammerspoon/codex_popup/overrides.json` | `:model` 런타임 override |

## 에러

| 상황 | 알림 |
|---|---|
| selection 캡처 실패 (secure input 등) | "secure input — selection 캡처 실패" |
| 비-텍스트 클립보드 | "클립보드가 텍스트 아님" |
| codex 실패 (네트워크/auth/모델 거부) | "✗ step N (...): \<codex stderr\>" |
| 빈 응답 | "codex 응답이 비어 있습니다" |
| 이미 실행 중 | "이미 실행 중입니다" |
| 미지원 슬래시 커맨드 | "unknown command :xyz" |

성공: 1.5초 이하 실행은 알림 생략 (클립보드만 갱신). 초과면 `✓ X.Xs`.

## 디자인 메모

- 합성은 **순차** (Unix pipe, Raskin/Archy 정신). 각 단계 = 독립 codex 호출. 단계 N+1은 단계 N의 *출력*만 봄 (단계 N의 *프롬프트*는 보지 못함).
- 한 단계라도 실패하면 전체 abort, **클립보드 미변경**.
- 시스템 프롬프트가 transform/generate/explain 모두 허용하도록 완화됨. 사용자가 "후속 질문 만들어줘" 같은 생성형 프롬프트를 써도 동작.
- Alias 이름은 Unicode 허용. 예약어와 공백·`\|`·`"`·`\`만 거부.
- Selection 캡처는 pasteboard changeCount 폴링 (10ms 간격, 300ms 타임아웃) + 텍스트 타입 검증 + 캡처 전 스냅샷 복원.
- 동시 호출 차단 (`state.inFlight`).
- Hammerspoon reload 시 in-flight task 종료 + tmp 파일 정리.

## 단위 테스트

```sh
brew install luajit   # 없으면
luajit codex_popup_test.lua
```
순수 함수 (parser, text helpers, alias 이름 검증) 검증. Hammerspoon이 필요 없는 부분만 다룸.

Chooser/codex/pasteboard는 manual smoke로 검증.

## v2/v3 계획

- v2: 스트리밍 출력, 토큰 사용량 표시, alias별 모델 override, 사용 빈도 ranking
- v3: alias 파라미터 (`tr {{lang}}`), branching/fan-out
- 보류: fused composition (`a + b`를 한 번에), 원본 클립보드 stash (Maccy 등 일반 매니저가 함)
