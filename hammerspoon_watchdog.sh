#!/bin/bash
# External watchdog for the Hammerspoon iPhone proximity-lock script.
#
# Background:
#   The Lua script polls Bluetooth RSSI on an hs.timer. In practice, a small
#   number of Macs observe the Hammerspoon process staying alive while all of
#   its internal timers silently stop firing. When that happens, nothing inside
#   Hammerspoon can recover itself — any in-process watchdog is stuck with
#   everything else. The only reliable recovery is an external process that
#   notices the freeze and restarts Hammerspoon.
#
#   This script is that external process. It is driven by a LaunchAgent (see
#   com.hammerspoon-watchdog.plist) on a short interval. Each run:
#     1. Looks at the mtime of the proximity-lock log file.
#     2. If the log has not been written to in STALE_THRESHOLD seconds, assumes
#        the polling loop is frozen and restarts Hammerspoon.
#     3. Otherwise, exits quietly.
#
#   The proximity-lock Lua script writes to the log file on every poll, so a
#   healthy system updates the log at least every few seconds. STALE_THRESHOLD
#   is deliberately well above the normal poll interval to avoid false
#   positives.
#
# Config:
#   LOG_FILE must match CONFIG.logFile in the Lua script.

set -u

LOG_FILE="$HOME/Library/Logs/iphone-proximity-lock.log"
WATCHDOG_LOG="$HOME/Library/Logs/hammerspoon-watchdog.log"
DISABLE_FLAG="$HOME/.proximity-lock-disabled"
STALE_THRESHOLD=90
RESTART_GRACE=120                       # don't restart again within this window
LOCK_DIR="$HOME/Library/Caches/hammerspoon-watchdog.lock"
RESTART_STAMP="$HOME/Library/Caches/hammerspoon-watchdog.last-restart"

now_ts=$(date +%s)
stamp=$(date "+%Y-%m-%d %H:%M:%S")

log() {
  echo "$stamp $1" >> "$WATCHDOG_LOG"
}

# If the user has placed a disable flag, do nothing.
# Remove the file to re-enable: rm ~/.proximity-lock-disabled
if [ -f "$DISABLE_FLAG" ]; then
  exit 0
fi

# Single-instance guard: mkdir is atomic, so overlapping launchd invocations
# (e.g. a slow restart run still going when the next 30s tick fires) bail out.
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  exit 0
fi
trap 'rmdir "$LOCK_DIR" 2>/dev/null' EXIT

if [ ! -f "$LOG_FILE" ]; then
  log "no log file at $LOG_FILE; skipping"
  exit 0
fi

# BSD stat (macOS) uses -f %m; fall back to GNU stat -c %Y for portability.
mtime=$(stat -f %m "$LOG_FILE" 2>/dev/null || stat -c %Y "$LOG_FILE" 2>/dev/null)
if [ -z "$mtime" ]; then
  log "could not stat $LOG_FILE; skipping"
  exit 0
fi
age=$((now_ts - mtime))

if [ "$age" -lt "$STALE_THRESHOLD" ]; then
  exit 0
fi

# Post-restart grace: a freshly relaunched Hammerspoon needs time to load config
# and write its first log line. Without this, the next 30s tick sees a still-stale
# log and kills the instance mid-boot — a relaunch storm.
if [ -f "$RESTART_STAMP" ]; then
  last_restart=$(cat "$RESTART_STAMP" 2>/dev/null || echo 0)
  case "$last_restart" in
    ''|*[!0-9]*) last_restart=0 ;;
  esac
  if [ "$((now_ts - last_restart))" -lt "$RESTART_GRACE" ]; then
    log "log stale for ${age}s but within ${RESTART_GRACE}s restart grace; skipping"
    exit 0
  fi
fi

log "log stale for ${age}s (threshold ${STALE_THRESHOLD}s); restarting Hammerspoon"

if pgrep -x Hammerspoon > /dev/null; then
  killall Hammerspoon
  # Give it a moment to actually die before relaunching.
  for i in 1 2 3 4 5; do
    if ! pgrep -x Hammerspoon > /dev/null; then
      break
    fi
    sleep 1
  done
  # If it still refuses to die, escalate — otherwise `open -a` just activates the
  # frozen instance and never reloads the config.
  if pgrep -x Hammerspoon > /dev/null; then
    log "Hammerspoon did not exit; sending SIGKILL"
    killall -9 Hammerspoon 2>/dev/null
    sleep 1
  fi
fi

echo "$now_ts" > "$RESTART_STAMP"
open -a Hammerspoon
# Touch the log so the booting instance isn't immediately judged stale before it
# writes its own first line.
touch "$LOG_FILE" 2>/dev/null
log "Hammerspoon restart issued"
