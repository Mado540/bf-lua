-- bf_idle.lua  v1  (Betaflight motor_idle scan / save / restore — MSP over CRSF)
-- EdgeTX 2.10.x (128x64 mono tested on RadioMaster Boxer; layout adapts to 212x64 / 480x272 colour)
-- PROPS OFF! Bench test only. Tests motors disarmed via MSP_SET_MOTOR (214) + RPM telemetry (139).
-- PAGE 1 = status, PAGE 2 = scan (ramp +10 idle units / 1.2 s), PAGE 3 = apply (save / restore)

local A_BF, A_RAD = 0xC8, 0xEA
local FT_REQ, FT_RSP, FT_WR = 0x7A, 0x7B, 0x7C
local CHUNK = 7
local TMO = 150
local CONFIRM_TICKS = 200
local STEP_TICKS = 120
local TELE_TICKS = 25
local STEP_IDLE = 10
local MIN_RPM = 300
local MAX_IDLE = 1200
local IDLE_DEF = 550
local BKFILE = "/SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt"
local BKFILE_OLD = "/SCRIPTS/TOOLS/bf_idle_backup.txt"

-- ---------------- layout ----------------
local W = LCD_W or 128
local COL = lcd.RGB ~= nil
local FONT = COL and MIDSIZE or SMLSIZE
local function sizeText(s)
  if lcd.sizeText then return lcd.sizeText(s, FONT) end
  return #s * 5
end
local LINE = COL and 30 or 7
local BOT = (LCD_H or 64) - LINE
local DOT = COL and 24 or 10
local function fit(s)
  if sizeText(s) > W - 2 then
    local n = #s
    while sizeText(string.sub(s, 1, n)) + DOT > W - 2 do n = n - 1 end
    s = string.sub(s, 1, n) .. ".."
  end
  return s
end
local function dtext(y, s)
  lcd.drawText(0, y, fit(s), FONT)
end

-- ---------------- transport (MSP v1 over CRSF) ----------------
local txB, txPos, txCrc, txBusy, txSeq, txFT
txPos, txCrc, txBusy, txSeq = 1, 0, false, 0
local expCmd
local awaiting, waitStart = false, 0
local rxBuf, rxSize, rxStarted, rxErr
local cb

local function now()
  local t = tonumber(getTime())
  if not t then t = 0 end
  return t
end

local function trim(s, n)
  s = tostring(s)
  if #s > n then return string.sub(s, 1, n) end
  return s
end

local msg, msgUntil = "", 0

local function msgNow(s)
  msg = s
  msgUntil = now() + 200
end

local function msp1(cmd, data)
  local t = { #data, cmd }
  for i = 1, #data do t[#t + 1] = data[i] end
  return t
end

local function busy()
  return txBusy or awaiting
end

local function startTx(isWrite, cmd, mspBytes, fn)
  if busy() then return false end
  txB = mspBytes
  txPos = 1; txCrc = 0
  txFT = isWrite and FT_WR or FT_REQ
  txBusy = true
  cb = fn
  expCmd = cmd
  rxStarted = false; rxBuf = {}; rxSize = 0; rxErr = false
  return true
end

local function send1(cmd, payload, fn)
  return startTx(false, cmd, msp1(cmd, payload), fn)
end

local function send1w(cmd, payload, fn)
  return startTx(true, cmd, msp1(cmd, payload), fn)
end

local function cancelPending()
  txBusy = false
  awaiting = false
  txB = nil
  cb = nil
  rxStarted = false
end

local function forceSend(isWrite, cmd, payload)
  if busy() then cancelPending() end
  startTx(isWrite, cmd, msp1(cmd, payload), nil)
end

local function txPump()
  if not txBusy or not txB then return end
  local status = (txSeq % 16) + 32
  if txPos == 1 then status = status + 16 end
  local p = { A_BF, A_RAD, status }
  local n = 0
  while n < CHUNK and txPos <= #txB do
    local b = txB[txPos]
    txCrc = bit32.bxor(txCrc, b)
    p[#p + 1] = b
    txPos = txPos + 1
    n = n + 1
  end
  local last = txPos > #txB
  if last then p[#p + 1] = txCrc end
  if crossfireTelemetryPush(txFT, p) then
    txSeq = (txSeq + 1) % 16
    if last then
      txBusy = false
      awaiting = true
      waitStart = now()
    end
  end
end

local function finish(data, err)
  local f = cb
  cb = nil
  awaiting = false
  txB = nil
  if f then f(data, err) end
end

local function rxFrame(data)
  if not data or #data < 5 then return end
  local status = data[3]
  local start = bit32.band(status, 16) ~= 0
  local idx
  if start then
    rxBuf = {}
    rxErr = bit32.band(status, 128) ~= 0
    rxSize = data[4] or 0
    local cmd = data[5] or -1
    idx = 6
    if rxSize == 255 then
      rxSize = (data[6] or 0) + 256 * (data[7] or 0)
      idx = 8
    end
    if cmd ~= expCmd then
      rxStarted = false
      return
    end
    rxStarted = true
  else
    if not rxStarted then return end
    idx = 4
  end
  while idx <= #data and #rxBuf < rxSize do
    rxBuf[#rxBuf + 1] = data[idx]
    idx = idx + 1
  end
  if #rxBuf >= rxSize then
    rxStarted = false
    finish(rxBuf, rxErr)
  end
end

local function poll()
  while true do
    local cmd, data = crossfireTelemetryPop()
    if cmd == nil then break end
    if cmd == FT_RSP and data and data[1] == A_RAD and data[2] == A_BF then
      rxFrame(data)
    end
  end
end

-- ---------------- state ----------------
local page = 1
local phase = 0
local tRefresh = 0
local armed, armedKnown = true, false
local motorIdle, advRaw
local mdn, dshotTele = 4, nil
local rpm = {}
local backup = nil
local result = nil
local scanActive = false
local scanConfirm = 0
local applyConfirm = 0
local cand = IDLE_DEF
local nextStepAt = 0
local goodReads = 0
local autoStop = false
local rebooted = false
local savedMsg = nil

local function u16(d, o)
  return (d[o] or 0) + (d[o + 1] or 0) * 256
end

local function u32(d, o)
  return (d[o] or 0) + (d[o + 1] or 0) * 256
       + (d[o + 2] or 0) * 65536 + (d[o + 3] or 0) * 16777216
end

local function pct(v)
  v = tonumber(v) or 0
  return math.floor(v / 100) .. "." .. math.floor((v % 100) / 10) .. "%"
end

local function idleStr(v)
  if not v then return "-" end
  return tostring(v) .. " (" .. pct(v) .. ")"
end

local function readBackupFile(path)
  if not io or not io.open then return nil end
  local ok, f = pcall(io.open, path, "r")
  if not ok or not f then return nil end
  local s = ""
  if io.read then
    local ok2, v = pcall(io.read, f, 16)
    if ok2 and v then s = tostring(v) end
  end
  if io.close then pcall(io.close, f) end
  local n = tonumber(string.match(s, "(%d+)"))
  if n and n >= 0 and n <= 2000 then return n end
  return nil
end

local function readBackup()
  local n = readBackupFile(BKFILE)
  if n then return n end
  return readBackupFile(BKFILE_OLD)
end

local function writeBackup(v)
  if not io or not io.open or not v then return false end
  local ok, f = pcall(io.open, BKFILE, "w")
  if not ok or not f then return false end
  local ok2 = true
  if io.write then ok2 = pcall(io.write, f, tostring(v)) end
  if io.close then pcall(io.close, f) end
  if ok2 then backup = v end
  return ok2
end

local function throttleFor(idle)
  return 1001 + math.floor((idle * 999 + 5000) / 10000)
end

local function motorPayload(thr)
  local p = {}
  for i = 1, mdn do
    p[#p + 1] = thr % 256
    p[#p + 1] = math.floor(thr / 256) % 256
  end
  return p
end

local function sendIdleThrottle()
  forceSend(true, 214, motorPayload(throttleFor(cand)))
end

local function zeroMotors()
  forceSend(true, 214, motorPayload(1000))
end

local function parseStatus(d)
  if d and #d >= 10 then
    local fl = u32(d, 7)
    armed = (fl % 2) == 1
    armedKnown = true
  end
end

local function parseAdv(d)
  if not d or #d < 8 then return end
  local raw = {}
  for i = 1, #d do raw[i] = d[i] end
  advRaw = raw
  motorIdle = u16(raw, 7)
end

local function parseMotorCfg(d)
  if not d or #d < 9 then return end
  mdn = math.max(1, math.min(8, d[7] or 4))
  dshotTele = d[9] or 0
end

local function parseTele(d)
  if not d or #d < 2 then return end
  local n = d[1] or 0
  rpm = {}
  for i = 1, n do
    local b = 2 + (i - 1) * 13
    if b + 3 <= #d then rpm[i] = u32(d, b) end
  end
  if scanActive then
    local all = true
    for i = 1, mdn do
      if (rpm[i] or 0) < MIN_RPM then all = false end
    end
    if all then
      goodReads = goodReads + 1
      if goodReads >= 2 then autoStop = true end
    else
      goodReads = 0
    end
  end
end

local function stopScan(ok, why)
  scanActive = false
  scanConfirm = 0
  autoStop = false
  goodReads = 0
  zeroMotors()
  if ok then
    result = cand
    msgNow(why or ("stopped at " .. tostring(cand)))
  else
    msgNow(why or "aborted")
  end
end

local function startScan()
  if not armedKnown then msgNow("wait: status") return end
  if armed then msgNow("BLOCKED: ARMED!") return end
  if not motorIdle then msgNow("idle not read") return end
  cand = motorIdle
  result = nil
  scanActive = true
  goodReads = 0
  autoStop = false
  sendIdleThrottle()
  nextStepAt = now() + STEP_TICKS
  tRefresh = now() + TELE_TICKS
  msgNow("scanning - PROPS OFF")
end

local function scanKey()
  if scanActive then
    stopScan(true, "stopped at " .. tostring(cand))
    return
  end
  if scanConfirm > 0 and now() <= scanConfirm then
    scanConfirm = 0
    startScan()
  else
    scanConfirm = now() + CONFIRM_TICKS
    msgNow("PROPS OFF? ENTER again")
  end
end

local function applyMode()
  if result and result ~= motorIdle then return "save", result end
  if not result and backup and backup ~= motorIdle then return "restore", backup end
  return nil, nil
end

local function applyIdle(v, saveOld)
  if not advRaw or #advRaw < 8 then msgNow("adv config not read") return end
  local p = {}
  for i = 1, #advRaw do p[i] = advRaw[i] end
  p[7] = v % 256
  p[8] = math.floor(v / 256) % 256
  if saveOld then
    if not writeBackup(motorIdle) then msgNow("backup write failed") return end
  end
  if send1w(91, p, function(d)
       if d then
         send1w(250, {}, function(d2)
           if d2 then
             motorIdle = v
             advRaw[7] = p[7]; advRaw[8] = p[8]
             savedMsg = (saveOld and ("Saved " .. v .. " - reboot") or ("Restored " .. v .. " - reboot"))
             rebooted = true
             send1w(68, { 0 }, function() end)
           else
             msgNow("EEPROM write failed")
           end
         end)
       else
         msgNow("config write failed")
       end
     end) then
    msgNow("writing...")
  else
    msgNow("busy, try again")
  end
end

local function applyKey()
  if rebooted then msgNow("reboot in progress") return end
  if busy() then msgNow("busy") return end
  if not armedKnown then msgNow("wait: status") return end
  if armed then msgNow("BLOCKED: ARMED!") return end
  local mode, target = applyMode()
  if not mode then
    if result and result == motorIdle then msgNow("already current")
    else msgNow("nothing to apply") end
    return
  end
  if applyConfirm > 0 and now() <= applyConfirm then
    applyConfirm = 0
    applyIdle(target, mode == "save")
  else
    applyConfirm = now() + CONFIRM_TICKS
    msgNow("press ENTER again")
  end
end

-- ---------------- draw ----------------
local function rpmStr()
  local t = {}
  for i = 1, mdn do
    t[#t + 1] = tostring(math.floor(rpm[i] or 0))
  end
  return table.concat(t, " ")
end

local function hlOr(default)
  if rebooted and savedMsg then return savedMsg end
  if phase == 99 then return "NO CRSF/ELRS MODULE!" end
  if now() < msgUntil then return msg end
  return default
end

local function drawStatus()
  local st = "?"
  if armedKnown then st = armed and "ARMED!" or "no" end
  dtext(0, "MOTOR IDLE  armed:" .. st)
  dtext(LINE, "Current: " .. idleStr(motorIdle))
  dtext(2 * LINE, "Backup: " .. (backup and idleStr(backup) or "none"))
  dtext(3 * LINE, "Result: " .. idleStr(result))
  local tel = "?"
  if dshotTele ~= nil then tel = (dshotTele ~= 0) and "on" or "OFF" end
  dtext(4 * LINE, "DShot telem: " .. tel)
  dtext(5 * LINE, "Props OFF before scan")
  dtext(BOT, trim(hlOr("PAGE> scan  EXIT=quit"), 30))
end

local function drawScan()
  dtext(0, "SCAN IDLE  PROPS OFF!")
  dtext(LINE, "Test idle: " .. idleStr(cand))
  dtext(2 * LINE, "RPM: " .. rpmStr())
  local row3
  if scanActive then row3 = "Ramping +10 each step"
  elseif result then row3 = "Stopped: found " .. tostring(result)
  else row3 = "Ready - ENT twice" end
  dtext(3 * LINE, row3)
  local row4
  if dshotTele == 0 then row4 = "Telem OFF - stop by hand"
  else row4 = "Auto-stop all >= " .. MIN_RPM .. " RPM" end
  dtext(4 * LINE, row4)
  dtext(5 * LINE, "Max idle " .. MAX_IDLE)
  dtext(BOT, trim(hlOr(scanActive and "ENT=stop  EXIT=abort" or "ENT=start  EXIT=back"), 30))
end

local function drawApply()
  local mode, target = applyMode()
  if mode == "save" then
    dtext(0, "SAVE NEW IDLE")
    dtext(LINE, "Current: " .. idleStr(motorIdle))
    dtext(2 * LINE, "New: " .. idleStr(target))
    local dv = (target or 0) - (motorIdle or 0)
    local sign = dv >= 0 and "+" or "-"
    if dv < 0 then dv = -dv end
    dtext(3 * LINE, "Delta: " .. sign .. dv .. " (" .. sign .. pct(dv) .. ")")
    dtext(4 * LINE, "ENT twice = save")
    dtext(5 * LINE, "Reboots FC after write")
  elseif mode == "restore" then
    dtext(0, "RESTORE IDLE")
    dtext(LINE, "Current: " .. idleStr(motorIdle))
    dtext(2 * LINE, "Backup: " .. idleStr(target))
    dtext(3 * LINE, "ENT twice = restore")
    dtext(4 * LINE, "Reboots FC after write")
    dtext(5 * LINE, "From bf_idle_backup.txt")
  elseif result and result == motorIdle then
    dtext(0, "SAVE NEW IDLE")
    dtext(LINE, "Current: " .. idleStr(motorIdle))
    dtext(2 * LINE, "Result = current")
    dtext(3 * LINE, "No change needed")
    dtext(4 * LINE, "PAGE> scan  EXIT=back")
  else
    dtext(0, "APPLY IDLE")
    dtext(LINE, "No scan result")
    dtext(2 * LINE, "Backup: " .. (backup and idleStr(backup) or "none"))
    dtext(3 * LINE, "Run SCAN page first")
  end
  dtext(BOT, trim(hlOr("PAGE> status  EXIT=back"), 30))
end

local function draw()
  lcd.clear()
  if page == 2 then drawScan()
  elseif page == 3 then drawApply()
  else drawStatus() end
end

-- ---------------- lifecycle ----------------
function init()
  page = 1
  phase = 0
  tRefresh = 0
  armed, armedKnown = true, false
  motorIdle, advRaw = nil, nil
  mdn, dshotTele = 4, nil
  rpm = {}
  result = nil
  scanActive = false
  scanConfirm = 0
  applyConfirm = 0
  cand = IDLE_DEF
  nextStepAt = 0
  goodReads = 0
  autoStop = false
  rebooted = false
  savedMsg = nil
  backup = readBackup()
  msg, msgUntil = "", 0
  if crossfireTelemetryPush() == nil then
    msgNow("NO CRSF/ELRS MODULE!")
    phase = 99
  else
    zeroMotors()
  end
end

function run(event, touchState)
  if event == EVT_VIRTUAL_EXIT then
    if scanActive then stopScan(false, "aborted") end
    if page ~= 1 then
      page = 1
      scanConfirm = 0
      applyConfirm = 0
      return 0
    end
    return 1
  end

  if event == EVT_VIRTUAL_NEXT_PAGE then
    if scanActive then stopScan(false, "aborted") end
    page = (page % 3) + 1
    scanConfirm = 0
    applyConfirm = 0
  elseif event == EVT_VIRTUAL_PREV_PAGE then
    if scanActive then stopScan(false, "aborted") end
    page = ((page - 2) % 3) + 1
    scanConfirm = 0
    applyConfirm = 0
  elseif event == EVT_VIRTUAL_ENTER then
    if page == 1 then
      phase = 0
      tRefresh = now()
      msgNow("refresh")
    elseif page == 2 then
      scanKey()
    else
      applyKey()
    end
  end

  poll()
  txPump()

  if awaiting then
    local nw = tonumber(now()) or 0
    local ws = tonumber(waitStart)
    if not ws then ws = nw; waitStart = ws end
    local dt = nw - ws
    if dt < 0 then dt = dt + 0x7FFFFFFF end
    if dt > TMO then
      finish(nil, nil)
    end
  end

  if scanActive and armedKnown and armed then
    stopScan(false, "BLOCKED: ARMED!")
  end
  if scanActive and autoStop then
    stopScan(true, "all spinning: " .. tostring(cand))
    autoStop = false
  end

  if not busy() and phase ~= 99 and not rebooted then
    if scanActive and now() >= nextStepAt then
      if cand + STEP_IDLE > MAX_IDLE then
        stopScan(false, "max idle " .. MAX_IDLE)
      else
        cand = cand + STEP_IDLE
        sendIdleThrottle()
        nextStepAt = now() + STEP_TICKS
        goodReads = 0
        msgNow("test " .. tostring(cand))
      end
    end
    if not busy() then
      if phase == 1 then
        if send1(150, {}, parseStatus) then phase = 2 end
      elseif phase == 2 then
        if send1(90, {}, parseAdv) then phase = 3 end
      elseif phase == 3 then
        if send1(131, {}, parseMotorCfg) then phase = 4 end
      elseif phase == 4 then
        if send1(139, {}, parseTele) then
          phase = 0
          tRefresh = now() + (scanActive and TELE_TICKS or 100)
        end
      elseif phase == 0 and now() >= tRefresh then
        phase = 1
      end
    end
  end

  draw()
  return 0
end

function exit()
  forceSend(true, 214, motorPayload(1000))
  for i = 1, 4 do
    if txBusy then txPump() end
  end
end

return { init = init, run = run, exit = exit }
