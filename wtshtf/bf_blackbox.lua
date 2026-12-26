-- bf_blackbox.lua  v1  (Betaflight BLACKBOX status + erase — MSP over CRSF)
-- EdgeTX 2.10.x (128x64 mono tested on RadioMaster Boxer; layout adapts to 212x64 / 480x272 colour)
-- PAGE 1 = status (flash size/used/free, device, rate, armed)
-- PAGE 2 = erase flash (double ENTER, only when disarmed and device=FLASH)
-- PAGE 3 = reboot FC into USB MSC mode (connect FC USB-C to phone OTG, copy .bbl)

local A_BF, A_RAD = 0xC8, 0xEA
local FT_REQ, FT_RSP, FT_WR = 0x7A, 0x7B, 0x7C
local CHUNK = 7
local TMO = 150
local CONFIRM_TICKS = 200
local REFRESH_TICKS = 100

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
local bbSup, bbDev, bbDenom, bbSample
local flFlags, flTotal, flUsed
local erasing = false
local confirmUntil = 0
local mscConfirm = 0
local mscSent = false

local DEV = { "NONE", "FLASH", "SD", "SERIAL", "VIRTUAL" }
local RATE = { "1/1", "1/2", "1/4", "1/8", "1/16" }

local function u32(d, o)
  return (d[o] or 0) + (d[o + 1] or 0) * 256
       + (d[o + 2] or 0) * 65536 + (d[o + 3] or 0) * 16777216
end

local function flashSup()
  return flFlags ~= nil and bit32.band(flFlags, 2) ~= 0 and (flTotal or 0) > 0
end

local function flashReady()
  return flFlags ~= nil and bit32.band(flFlags, 1) ~= 0
end

local function parseStatus(d)
  if d and #d >= 10 then
    local fl = u32(d, 7)
    armed = (fl % 2) == 1
    armedKnown = true
  end
end

local function parseBB(d)
  if not d then return end
  bbSup = d[1] or 0
  bbDev = d[2] or 0
  bbDenom = d[4] or 0
  bbSample = d[7]
end

local function parseFlash(d)
  if not d then return end
  flFlags = d[1] or 0
  flTotal = u32(d, 6)
  flUsed = u32(d, 10)
  if erasing and flashReady() and (flUsed or 0) == 0 then
    erasing = false
  end
end

local function fsize(b)
  b = tonumber(b) or 0
  if b >= 1048576 then
    local t = math.floor(b * 10 / 1048576)
    return math.floor(t / 10) .. "." .. (t % 10) .. " MB"
  elseif b >= 1024 then
    return math.floor(b / 1024) .. " KB"
  end
  return b .. " B"
end

local function stateStr()
  if flFlags == nil then return "reading..." end
  if not flashSup() then return "NO FLASH" end
  if erasing then return "erasing..." end
  if not flashReady() then return "NOT READY" end
  if (flUsed or 0) >= (flTotal or 1) then return "FULL - erase!" end
  return "READY"
end

local function startErase()
  if busy() then msgNow("busy, try again") return end
  if not armedKnown then msgNow("wait: status") return end
  if armed then msgNow("BLOCKED: ARMED!") return end
  if not flashSup() then msgNow("no flash") return end
  if (bbDev or -1) ~= 1 then msgNow("device is not FLASH") return end
  erasing = true
  confirmUntil = 0
  tRefresh = now() + REFRESH_TICKS
  if send1w(72, {}, function(d)
       if d then msgNow("erase sent") else msgNow("no reply") end
     end) then
    msgNow("erasing...")
  else
    erasing = false
    msgNow("busy, try again")
  end
end

local function mscKey()
  if mscSent then msgNow("reboot in progress") return end
  if busy() then msgNow("busy") return end
  if not armedKnown then msgNow("wait: status") return end
  if armed then msgNow("BLOCKED: ARMED!") return end
  if not flashSup() then msgNow("no flash") return end
  if mscConfirm > 0 and now() <= mscConfirm then
    mscConfirm = 0
    if send1w(68, { 2 }, function() end) then
      mscSent = true
      msgNow("rebooting to MSC...")
    else
      msgNow("busy, try again")
    end
  else
    mscConfirm = now() + CONFIRM_TICKS
    msgNow("press ENTER again")
  end
end

local function eraseKey()
  if busy() then msgNow("busy") return end
  if not armedKnown then msgNow("wait: status") return end
  if armed then msgNow("BLOCKED: ARMED!") return end
  if not flashSup() then msgNow("no flash") return end
  if (bbDev or -1) ~= 1 then msgNow("device is not FLASH") return end
  if erasing then msgNow("erasing...") return end
  if confirmUntil > 0 and now() <= confirmUntil then
    confirmUntil = 0
    startErase()
  else
    confirmUntil = now() + CONFIRM_TICKS
    msgNow("press ENTER again")
  end
end

-- ---------------- draw ----------------
local function drawMain()
  local st = "?"
  if armedKnown then st = armed and "ARMED!" or "no" end
  dtext(0, "BLACKBOX  armed:" .. st)
  if bbSup == 0 then
    dtext(LINE, "BB: not supported")
  else
    local dev = DEV[(bbDev or 0) + 1] or "?"
    local rate = "-"
    if bbSup then
      rate = RATE[(bbSample or 255) + 1]
      if not rate then rate = "1/" .. tostring(bbDenom or "?") end
    end
    dtext(LINE, "Dev: " .. dev .. "  Rate: " .. rate)
  end
  if flashSup() then
    local total, used = flTotal or 0, flUsed or 0
    local pct = total > 0 and math.floor(used * 100 / total + 1 / 2) or 0
    dtext(2 * LINE, "Flash: " .. fsize(total))
    dtext(3 * LINE, "Used: " .. pct .. "% (" .. fsize(used) .. ")")
    local free = total - used
    if free < 0 then free = 0 end
    dtext(4 * LINE, "Free: " .. fsize(free))
  else
    dtext(2 * LINE, "Flash: none")
    dtext(3 * LINE, "Used: -")
    dtext(4 * LINE, "Free: -")
  end
  dtext(5 * LINE, "State: " .. stateStr())
  local hl
  if phase == 99 and not mscSent then hl = "NO CRSF/ELRS MODULE!"
  elseif now() < msgUntil then hl = msg
  else hl = "ENT=refresh  PAGE> erase" end
  dtext(BOT, trim(hl, 30))
end

local function drawErase()
  dtext(0, "ERASE FLASH?")
  dtext(LINE, "Deletes all blackbox")
  dtext(2 * LINE, "logs on the FC.")
  if not flashSup() then
    dtext(3 * LINE, "No flash found")
  elseif (bbDev or 0) ~= 1 then
    dtext(3 * LINE, "Device is " .. (DEV[(bbDev or 0) + 1] or "?"))
  elseif armedKnown and armed then
    dtext(3 * LINE, "ARMED - can't erase")
  elseif erasing then
    dtext(3 * LINE, "Erasing... wait")
  else
    dtext(3 * LINE, "ENT twice to erase")
  end
  dtext(4 * LINE, "This cannot be undone")
  local hl
  if phase == 99 and not mscSent then hl = "NO CRSF/ELRS MODULE!"
  elseif now() < msgUntil then hl = msg
  else hl = "EXIT=back  PAGE> MSC" end
  dtext(BOT, trim(hl, 30))
end

local function drawMsc()
  dtext(0, "USB MSC MODE")
  dtext(LINE, "1. Connect USB-C to")
  dtext(2 * LINE, "   phone (OTG host)")
  if mscSent then
    dtext(3 * LINE, "Rebooting to MSC...")
  else
    dtext(3 * LINE, "ENT twice to reboot")
  end
  dtext(4 * LINE, "Copy .bbl files to phone")
  local hl
  if mscSent then hl = "Then power-cycle FC"
  elseif phase == 99 then hl = "NO CRSF/ELRS MODULE!"
  elseif now() < msgUntil then hl = msg
  else hl = "EXIT=back  PAGE> status" end
  dtext(BOT, trim(hl, 30))
end

local function draw()
  lcd.clear()
  if page == 2 then drawErase()
  elseif page == 3 then drawMsc()
  else drawMain() end
end

-- ---------------- lifecycle ----------------
function init()
  page = 1
  phase = 0
  tRefresh = 0
  armed, armedKnown = true, false
  bbSup, bbDev, bbDenom, bbSample = nil, nil, nil, nil
  flFlags, flTotal, flUsed = nil, nil, nil
  erasing = false
  confirmUntil = 0
  mscConfirm = 0
  mscSent = false
  msg, msgUntil = "", 0
  if crossfireTelemetryPush() == nil then
    msgNow("NO CRSF/ELRS MODULE!")
    phase = 99
  end
end

function run(event, touchState)
  if event == EVT_VIRTUAL_EXIT then
    if page ~= 1 then
      page = 1
      confirmUntil = 0
      mscConfirm = 0
      return 0
    end
    return 1
  end

  if event == EVT_VIRTUAL_NEXT_PAGE then
    page = (page % 3) + 1
    confirmUntil = 0
    mscConfirm = 0
  elseif event == EVT_VIRTUAL_PREV_PAGE then
    page = ((page - 2) % 3) + 1
    confirmUntil = 0
    mscConfirm = 0
  elseif event == EVT_VIRTUAL_ENTER then
    if page == 1 then
      phase = 0
      tRefresh = now()
      msgNow("refresh")
    elseif page == 2 then
      eraseKey()
    else
      mscKey()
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

  if not busy() and phase ~= 99 and not mscSent then
    if phase == 1 then
      if send1(150, {}, parseStatus) then phase = 2 end
    elseif phase == 2 then
      if send1(80, {}, parseBB) then phase = 3 end
    elseif phase == 3 then
      if send1(70, {}, parseFlash) then phase = 4 end
    elseif phase == 4 then
      phase = 0
      tRefresh = now() + REFRESH_TICKS
    elseif phase == 0 and now() >= tRefresh then
      phase = 1
    end
  end

  draw()
  return 0
end

function exit()
end

return { init = init, run = run, exit = exit }
