이 프롬프트를 그대로 복사해서 Codex/Claude Code 같은 로컬 코딩 에이전트에 붙여 넣어 주세요.

이 스크립트는 `macOS + iPhone + Hammerspoon` 조합 기준입니다. 다른 플랫폼에서도 비슷한 자동 잠금 흐름을 만들 수 있고, 아래 키워드는 탐색 시작점으로 쓸 만합니다.

- 맥북 + 안드로이드: `Hammerspoon + Tasker + Bluetooth presence`
- 윈도 + 아이폰: `PowerShell/AutoHotkey + iPhone presence + Shortcuts/Home Assistant`
- 윈도 + 안드로이드: `PowerShell/AutoHotkey + Tasker/KDE Connect + Bluetooth presence`

기본 동작은 단순합니다. `5초`마다 Bluetooth RSSI를 읽고, 최근 `4개` 샘플이 모두 임계값 밖이면 잠금을 시도합니다. 체감상 대략 `20초` 정도 멀어진 상태를 보는 보수적인 기본값입니다. 다만 RSSI는 실제 거리와 1:1로 대응하지 않고 꽤 흔들립니다. 같은 자리에서도 몸 방향, 벽, 가방, 책상, 주변 전파 환경 때문에 값이 달라질 수 있습니다. 필요하면 `trustedWifiSSIDs`로 집 Wi-Fi나 개인 핫스팟에서는 자동 잠금을 끌 수 있습니다.

이 저장소에는 Lua 스크립트와 함께 **외부 watchdog**(`hammerspoon_watchdog.sh` + `com.hammerspoon-watchdog.plist`)도 포함되어 있습니다. 일부 Mac에서 Hammerspoon 프로세스는 살아있는데 내부 `hs.timer`가 조용히 멈추는 상태가 관찰됩니다(특히 sleep/wake 사이클 직후). 이에 대비해 두 단계의 복구 장치가 있습니다:

1. **In-process recovery**: Lua 스크립트 자체가 `hs.timer`와 별도의 dispatch 경로(`hs.task /bin/sleep` 체인)로 heartbeat를 돌리고, `performCheck`가 일정 시간 이상 silent하면 자동으로 polling 타이머 체인을 재시작합니다. wake 직후 1~2초 안에 복구되는 게 일반적입니다.
2. **External launchd watchdog**: in-process 복구가 어떤 이유로든 실패해서 로그가 90초 이상 정체되면, launchd 에이전트가 Hammerspoon 프로세스를 통째로 재시작합니다. 마지막 안전망입니다.

두 단계 모두 설치해 주세요. Lua-only 단계는 빠르고 깔끔하지만 Hammerspoon runloop 자체가 멎는 드문 케이스는 잡지 못하고, 외부 단계만 두면 wake 후 복구까지 분 단위 공백이 생길 수 있습니다.

```text
이 맥에 Hammerspoon 기반 iPhone 거리 감지 자동 잠금 스크립트를 설치해 주세요.

목적:
- 사용자가 맥북에서 멀어졌을 때 열린 세션이 오래 방치되지 않게 해 주세요.
- 이 설정은 물리적 접근, 어깨너머 보기, 분실/도난 상황 노출, 사회공학과 결합된 무단 접근 위험을 줄이기 위한 보조 통제입니다.
- 강한 인증을 대체하는 장치는 아니며, FileVault, 로그인 비밀번호, 회사 보안 정책, 기본 화면 잠금 정책을 약화하거나 대체하지 마세요.

전제와 제약:
- 이 작업은 `macOS`에서만 진행하세요.
- `Hammerspoon` 설치와 `손쉬운 사용(Accessibility)` 권한 부여가 가능한 계정이 아니면 중단하고 이유를 설명하세요.
- 관리형 회사 맥이나 `MDM` 정책 때문에 앱 설치, 로그인 항목 등록, 접근성 권한 허용이 막혀 있으면 우회하지 말고 그 지점에서 멈추세요.
- macOS의 `App Nap` 비활성화 설정(`defaults write ... NSAppSleepDisabled`)을 아래 단계에서 적용해 주세요. App Nap이 켜져 있으면 Hammerspoon이 idle 상태에서 throttling 되어 RSSI 폴링이 느려지거나 멎을 수 있고, 이걸 끄는 게 첫 번째 방어선입니다. 두 번째 방어선(in-process heartbeat)과 세 번째 방어선(외부 watchdog)은 Lua 스크립트와 watchdog plist 안에 이미 들어 있습니다.
- 기존 `~/.hammerspoon/init.lua`와 다른 사용자 설정을 임의로 덮어쓰지 말고, 변경이 필요하면 먼저 상태를 설명하고 백업 파일을 만든 뒤 최소 수정만 하세요.
- 아래 작업은 자동으로 강행하지 말고 직전에 짧게 확인을 받으세요: `Hammerspoon 설치`, `~/.hammerspoon/init.lua 수정`, `로그인 시 자동 실행 설정`, `defaults write org.hammerspoon.Hammerspoon NSAppSleepDisabled -bool YES` 실행, `~/Library/LaunchAgents/` 아래에 watchdog plist 배치와 `launchctl load`.
- 개인 장치명, 블루투스 주소, 사용자 경로 같은 식별자는 예시 값으로 남기지 말고 이 Mac과 이 iPhone에 맞게만 넣으세요. 답변에 전체 블루투스 주소를 그대로 재출력하지 말고 필요하면 일부만 마스킹하세요.
- 가능하면 `system_profiler -json SPBluetoothDataType`를 우선 사용하고, 실패할 때만 텍스트 출력을 보조로 사용하세요.
- 파괴적 명령, 보안 정책 우회, 기존 보안 설정 완화는 하지 마세요.

설치와 설정:
1. Hammerspoon이 없으면 설치해 주세요.
   - Homebrew가 있으면 `brew install --cask hammerspoon` 사용.
2. 이 Mac이 Bluetooth RSSI를 실제로 노출하는지 먼저 확인해 주세요.
   - 명령: `system_profiler SPBluetoothDataType | grep -iE "^\\s*rssi:"`
   - 최소 한 줄 이상의 `RSSI: -NN` 출력이 나와야 합니다. 나오면 진행해 주세요.
   - 아무것도 안 나오면 이 macOS 빌드에서 `system_profiler SPBluetoothDataType`이 RSSI 필드를 채워 주지 않는 상태라는 뜻입니다. 이 스크립트의 핵심 입력이 없으니 설치를 **중단**하고 사용자에게 이유를 설명해 주세요. 상황에 따라 macOS 업데이트 직후 일시적으로 안 나올 수도 있으니 잠시 후 재확인을 권해도 됩니다.
   - 참고: iPhone이 가까이 있고 Mac과 Bluetooth가 켜져 있는 상태에서 확인해 주세요. 장치가 한 대도 안 잡히면 RSSI도 안 나옵니다.
3. `~/.hammerspoon/` 디렉토리가 없으면 만들어 주세요.
4. 이 저장소의 `iphone_proximity_lock.lua`를 `~/.hammerspoon/iphone_proximity_lock.lua`로 저장해 주세요.
5. `~/.hammerspoon/init.lua`를 만들거나 업데이트해서 `iphone_proximity_lock.lua`를 로드해 주세요.
   - `init.lua` 상단에 `require("hs.ipc")`를 함께 넣어 주세요. 이게 있으면 설치 후 이 단계에서 `hs -c "hs.reload()"` 같은 커맨드라인 도구로 검증과 재로드를 할 수 있습니다. 처음 로드될 때 `hs` CLI 설치 확인 팝업이 뜰 수 있는데, 그러면 사용자에게 어떤 권한인지 설명하고 허용 여부를 확인받으세요.
6. `Hammerspoon`에 대해 macOS `App Nap`을 비활성화해 주세요.
   - 명령: `defaults write org.hammerspoon.Hammerspoon NSAppSleepDisabled -bool YES`
   - App Nap이 켜져 있으면 macOS가 idle 상태의 `Hammerspoon` 프로세스를 suspend/throttle 해서 RSSI 폴링이 느려지거나 일시적으로 멎을 수 있습니다. 이게 첫 번째 방어선입니다. 스크립트 자체에도 in-process heartbeat가 들어 있고 외부 launchd watchdog도 함께 설치되지만, 이 설정 없이 그쪽들에만 의존하면 복구 latency가 길어집니다.
   - 이 설정은 다음 `Hammerspoon` 재시작부터 적용됩니다. 아래 단계에서 `Hammerspoon`을 실행할 때 자연스럽게 반영됩니다.
   - 되돌리려면: `defaults delete org.hammerspoon.Hammerspoon NSAppSleepDisabled` 후 `Hammerspoon`을 재시작하세요.
7. Hammerspoon을 실행해 주세요.
8. 로그인 시 자동 실행되게 설정해 주세요.
9. 제 iPhone의 Bluetooth 이름과 Bluetooth 주소를 찾아서 스크립트의 `targetName`, `targetAddress`에 넣어 주세요.
10. 기본값은 유지하되 너무 공격적으로 잠기지 않도록 보수적인 값부터 시작해 주세요.
11. 집처럼 내가 명시적으로 신뢰하는 네트워크에서는 자동 잠금을 끄고 싶다면 `trustedWifiSSIDs`에 해당 SSID를 넣어 주세요. 이 값은 기본적으로 비워 두고, 사용자가 요청한 경우에만 추가해 주세요.
12. 외부 watchdog을 설치해 주세요. 이건 선택이 아니라 권장사항입니다. Lua 스크립트 안에 in-process heartbeat가 이미 들어 있어 대부분의 sleep/wake 복구는 그쪽에서 처리하지만, Hammerspoon runloop 자체가 통째로 멎는 드문 경우는 외부 프로세스만이 회복시킬 수 있습니다.
    - 이 저장소의 `hammerspoon_watchdog.sh`를 사용자가 선택한 디렉토리에 저장해 주세요. 예: `~/bin/hammerspoon_watchdog.sh` 또는 이 Lua 스크립트와 같은 폴더. 실행 권한을 부여해 주세요 (`chmod +x`).
    - 이 스크립트는 기본적으로 `$HOME/Library/Logs/iphone-proximity-lock.log`의 mtime을 보고 `90초` 이상 멈춰 있으면 `killall Hammerspoon` 후 `open -a Hammerspoon`으로 재시작합니다. Lua 스크립트의 `logFile` 경로를 바꿨다면 watchdog의 `LOG_FILE`도 같은 값으로 맞춰 주세요.
    - 이 저장소의 `com.hammerspoon-watchdog.plist` 템플릿을 `~/Library/LaunchAgents/com.hammerspoon-watchdog.plist`에 저장하고, 안의 `__WATCHDOG_SH_PATH__`를 위에서 저장한 `hammerspoon_watchdog.sh`의 **절대 경로**로 치환해 주세요.
    - 같은 plist 안의 `__WATCHDOG_LOG_DIR__`도 이 에이전트의 stdout/stderr를 둘 **절대 경로** 로그 디렉토리로 치환해 주세요. `$HOME/Library/Logs`(예: `/Users/<사용자>/Library/Logs`)를 쓰면 됩니다. launchd는 이 경로에서 `~`/`$HOME`를 확장하지 않으므로 반드시 절대 경로여야 합니다. 기본값이던 world-writable `/tmp` 대신 사용자 소유 디렉토리를 쓰면 다른 로컬 사용자가 로그 파일을 미리 만들거나 심볼릭 링크로 가로채는 걸 막을 수 있습니다(정상 동작 시 이 파일들은 비어 있습니다).
    - `launchctl load ~/Library/LaunchAgents/com.hammerspoon-watchdog.plist`로 로드해 주세요. 이후 30초마다 실행되고, 로그가 신선하면 아무 일도 하지 않고 즉시 종료합니다.
    - 나중에 제거하고 싶다면 `launchctl unload ~/Library/LaunchAgents/com.hammerspoon-watchdog.plist` 후 plist 파일을 지우면 됩니다.
13. 일시적으로 proximity lock 전체(Lua 스크립트 + watchdog)를 끄고 싶을 때는 `touch ~/.proximity-lock-disabled` 한 줄이면 됩니다. 이 파일이 존재하면 Lua 스크립트도 폴링을 멈추고, watchdog도 Hammerspoon을 재시작하지 않습니다. 다시 켜려면 `rm ~/.proximity-lock-disabled` 후 Hammerspoon을 재시작(`open -a Hammerspoon`)하면 됩니다. `launchctl` 명령은 필요 없습니다.

기본 추천값:
- `pollIntervalSeconds = 5`
- `awaySampleCount = 4`
- `awayRssiThreshold = -70`
- `rearmRssiThreshold = -62`
- `lockAttemptCooldownSeconds = 20`
- `missingCountsAsAway = false`
- `trustedWifiSSIDs = {}`
- `logFile = ~/Library/Logs/iphone-proximity-lock.log`
- 과도한 디버그 로깅은 기본값으로 켜 두지 마세요.

설명에 포함할 내용:
- 기본값 기준으로는 `5초`마다 RSSI를 읽고 최근 `4개` 샘플이 모두 임계값 밖이면 잠금을 시도하므로, 체감상 약 `20초` 동안 iPhone이 충분히 멀리 있거나 신호가 약한 상태일 때 반응한다고 설명해 주세요.
- 이것은 정확한 미터 측정이 아니라 RSSI 기반 추정이며, 실내에서는 대략 몇 미터 이상에서 반응할 수 있다고만 설명하고 환경에 따라 크게 달라질 수 있다고 밝혀 주세요.
- iPhone과 Mac이 거의 움직이지 않아도 RSSI 수치가 꽤 유동적이고 같은 자리에서도 흔들릴 수 있다고 설명해 주세요.
- `trustedWifiSSIDs`를 쓰면 집 Wi-Fi나 개인 핫스팟 같은 특정 SSID에 연결된 동안 자동 잠금을 비활성화할 수 있지만, 이 예외는 사용자가 명시적으로 원할 때만 켜야 한다고 설명해 주세요.
- iPhone Bluetooth 테스트는 제어센터 토글보다 `설정 > Bluetooth`에서 완전히 끄거나 `비행기 모드`로 테스트하는 편이 더 정확하다고 설명해 주세요.
- `hs.caffeinate.lockScreen()`은 macOS 업데이트에 따라 동작이 달라질 수 있고, 필요하면 스크린세이버 시작 방식을 보조로 쓸 수 있다고 설명해 주세요.
- 로그에 `Heartbeat:` / `TaskHeartbeat:` 라인이 주기적으로 찍히는 게 정상입니다. `silence=...s`가 임계값 안이면 건강한 상태이고, `task_heartbeat_restart` / `heartbeat_restart` 라인은 in-process 복구가 발동했다는 뜻이므로 sleep/wake 직후에는 종종 보일 수 있다고 설명해 주세요. `~/Library/Logs/hammerspoon-watchdog.log`에 `restarting Hammerspoon` 라인이 보이면 외부 watchdog까지 동원돼 프로세스가 통째로 재시작된 것이라고 설명해 주세요.
- 일시적으로 기능을 끄고 싶으면 `touch ~/.proximity-lock-disabled`로 플래그 파일을 만들면 된다고 설명해 주세요. 이 파일이 있으면 Lua 스크립트가 폴링을 멈추고 watchdog도 Hammerspoon을 재시작하지 않습니다. 다시 활성화하려면 `rm ~/.proximity-lock-disabled` 후 Hammerspoon을 재시작하면 됩니다. `launchctl` 명령을 다룰 필요가 없다고 설명해 주세요.
- 이 스크립트는 보안 보조 수단이지, iPhone이 가까우면 자동으로 안전하다고 보장하는 인증 장치는 아니라고 설명해 주세요.

권한과 검증:
- macOS 권한 팝업이 뜨면 무엇을 허용해야 하는지 설명해 주세요.
- `손쉬운 사용(Accessibility)` 권한이 필요한 이유를 짧게 설명해 주세요.
- Hammerspoon에서 화면 잠금이 실제로 되는지 확인해 주세요.
- Hammerspoon이 실행 중인지 확인해 주세요.
- `defaults read org.hammerspoon.Hammerspoon NSAppSleepDisabled`가 `1`을 돌려주는지 확인해 주세요.
- `launchctl list | grep hammerspoon-watchdog`으로 watchdog 에이전트가 로드되어 있는지 확인해 주세요. 직전 exit status가 `0`이어야 정상입니다.
- `~/Library/Logs/hammerspoon-watchdog.log`가 존재한다면 (최초 stale 감지 전이면 없을 수 있음) 비정상 재시작 흔적이 있는지 확인해 주세요. 설치 직후 이 파일이 없는 건 정상입니다.
- 최근 로그 몇 줄을 보여 주고, 현재 감시 규칙을 짧게 요약해 주세요.
- 최종적으로 어떤 값들이 설정되었는지 알려 주세요.
- `targetAddress`는 일부만 마스킹해서 알려 주세요.
```
