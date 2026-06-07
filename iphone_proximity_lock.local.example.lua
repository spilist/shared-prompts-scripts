-- iphone_proximity_lock.local.example.lua
--
-- Copy this file to `iphone_proximity_lock.local.lua` (same folder) and fill in
-- your values. That file is gitignored, so your iPhone name / Bluetooth address
-- / home Wi-Fi SSIDs never get committed. Any key you set here overrides the
-- matching key in iphone_proximity_lock.lua's CONFIG table; omit keys to keep
-- the default.
return {
  -- Required: identify your iPhone (name, Bluetooth address, or both).
  targetName    = "YOUR_IPHONE_NAME",
  targetAddress = "AA:BB:CC:DD:EE:FF",

  -- Optional: Wi-Fi networks where auto-lock should stay off (e.g. home).
  -- Needs Location Services permission for Hammerspoon (macOS Sonoma+) to read
  -- the current SSID; without it this bypass silently won't engage.
  trustedWifiSSIDs = {},

  -- Optional tuning overrides (public defaults shown):
  -- awayRssiThreshold          = -70,
  -- rearmRssiThreshold         = -62,
  -- lockAttemptCooldownSeconds = 20,

  -- Optional debug state:
  -- debug   = false,
  -- logFile = (os.getenv("HOME") or "") .. "/Library/Logs/iphone-proximity-lock.log",
}
