-- bf_probe.lua  v3  (BF info probe + MOTOR TEST + MOTOR MAP + MODES editor)
-- EdgeTX 2.10.x, mono 128x64 (RadioMaster Boxer)
-- PAGE 1 = probe (read-only)
-- PAGE 2 = motor test (WRITES: MSP_SET_MOTOR 214, DShot 0x3003) — PROPS OFF!
-- PAGE 3 = motor map: mixer + layout + reorder wizard (0x3002 + EEPROM 250)
-- PAGE 4 = modes: slot list + wizard (MSP_SET_MODE_RANGE 35 + EEPROM 250)
-- PAGE keys cycle pages. EXIT: page 2/3/4 -> zero + page 1, page 1 -> quit.

local A_BF, A_RAD = 0xC8, 0xEA
local FT_REQ, FT_RSP, FT_WR = 0x7A, 0x7B, 0x7C
local CHUNK = 7
local TMO = 150            -- 1.5 s (10 ms ticks)
local SPIN_TICKS = 300     -- 3.0 s spin window
local CONFIRM_TICKS = 200  -- 2.0 s confirm window
local WIZPWR = 1080
local WIZ_SPIN_TICKS = 150 -- 1.5 s wizard spin

local PROTO = { "PWM", "OS125", "OS42", "MSHOT", "BRUSH",
                "D150", "D300", "D600", "PROSH", "OFF", "CAN" }
local POWERS = { 1050, 1075, 1100, 1125, 1150, 1200 }
local CORNERS = { "FL", "FR", "RL", "RR" }

-- ---------------- transport state ----------------
local txB, txPos, txCrc, txVer, txBusy, txSeq, txFT
txPos, txCrc, txVer, txBusy, txSeq = 1, 0, 1, false, 0
local expCmd
local awaiting, waitStart = false, 0
local rxBuf, rxSize, rxStarted, rxErr
local cb

-- ---------------- pages / state ----------------
local page = 1
local r, pq, pi, probeStage
local msg, msgUntil = "", 0
local later = nil

-- motor page
local mSel = 1            -- 1..mcount, 0 = ALL
local pIdx = 3            -- POWERS index (1100)
local focus = 1
local isSpin = false
local spinUntil = 0
local armed, armedKnown = true, false
local tele = nil
local tTele, tStatus = 0, 0
local confirmFocus, confirmUntil = nil, 0

-- map page
local mixMode, mixRev
local mapCur
local mapInitPhase = 3
local wizActive = false
local wizStep = 1
local wizAns = {}
local wizCornerSel = 1
local wizNew = nil
local wizConfirm = 0

-- modes page (page 4)
local mr                 -- 20 slots: {perm=, aux=, st=, en=}
local boxList            -- array of {id=, name=} (from 116/119)
local namesStr
local modesPhase = 4     -- 1=read 34, 2=read 116, 3=read 119, 4=done
local msel = 1           -- selected slot 1..20
local mw = 0             -- 0=list, 1=mode select, 2=capture, 3=confirm
local mwMode = 1
local mwMn, mwMx
local mwChan = 0
local mwSt, mwEn = 0, 48
local mwConfirm = 0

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

local function msgNow(s)
  msg = s
  msgUntil = now() + 200
end

local function msp1(cmd, data)
  local t = { #data, cmd }
  for i = 1, #data do t[#t + 1] = data[i] end
  return t
end

local function msp2(cmd, data)
  local t = { 0, cmd % 256, math.floor(cmd / 256) % 256,
              #data % 256, math.floor(#data / 256) % 256 }
  for i = 1, #data do t[#t + 1] = data[i] end
  return t
end

local function busy()
  return txBusy or awaiting
end

local function startTx(ver, isWrite, cmd, mspBytes, fn)
  if busy() then return false end
  txB = mspBytes
  txPos = 1; txCrc = 0; txVer = ver
  txFT = isWrite and FT_WR or FT_REQ
  txBusy = true
  cb = fn
  expCmd = cmd
  rxStarted = false; rxBuf = {}; rxSize = 0; rxErr = false
  return true
end

local function send1(cmd, payload, fn)
  return startTx(1, false, cmd, msp1(cmd, payload), fn)
end

local function send1w(cmd, payload, fn)
  return startTx(1, true, cmd, msp1(cmd, payload), fn)
end

local function send2(cmd, payload, fn, isWrite)
  return startTx(2, isWrite or false, cmd, msp2(cmd, payload), fn)
end

local function cancelPending()
  txBusy = false
  awaiting = false
  txB = nil
  cb = nil
  rxStarted = false
end

local function forceSend(ver, isWrite, cmd, payload)
  if busy() then cancelPending() end
  local bytes = (ver == 2) and msp2(cmd, payload) or msp1(cmd, payload)
  startTx(ver, isWrite, cmd, bytes, nil)
end

local function txPump()
  if not txBusy or not txB then return end
  local status = (txSeq % 16) + txVer * 32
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
  if not data or #data < 4 then return end
  local status = data[3]
  local ver = math.floor(status / 32) % 4
  local start = bit32.band(status, 16) ~= 0
  local idx, cmd
  if start then
    rxBuf = {}
    rxErr = bit32.band(status, 128) ~= 0
    if ver == 1 then
      rxSize = data[4] or 0
      cmd = data[5] or -1
      idx = 6
      if rxSize == 255 then
        rxSize = (data[6] or 0) + 256 * (data[7] or 0)
        idx = 8
      end
    else
      cmd = (data[5] or 0) + 256 * (data[6] or 0)
      rxSize = (data[7] or 0) + 256 * (data[8] or 0)
      idx = 9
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

-- ---------------- probe page ----------------
local function probeReset()
  if busy() then cancelPending() end
  r = {
    etx = getVersion and getVersion() or "?",
    api = "-", variant = "----", ver = "-",
    proto = "-", motors = "-", bd = "-", mdn = 4,
    modes = "-", feat = "-", tele = nil, cli = "-",
  }
  pi = 0
  pq = {
    { v = 1, cmd = 1, p = {},
      d = function(d) r.api = (d[2] or 0) .. "." .. (d[3] or 0) end },
    { v = 1, cmd = 2, p = {},
      d = function(d)
        local s = ""
        for i = 1, math.min(4, #d) do s = s .. string.char(d[i]) end
        r.variant = s
      end },
    { v = 1, cmd = 3, p = {},
      d = function(d)
        r.ver = (d[1] or 0) .. "." .. (d[2] or 0) .. "." .. (d[3] or 0)
      end },
    { v = 1, cmd = 90, p = {},
      d = function(d)
        local p = d[4] or 0
        r.proto = PROTO[p + 1] or ("P" .. p)
      end },
    { v = 1, cmd = 131, p = {},
      d = function(d)
        r.motors = tostring(d[7] or "?")
        local n = tonumber(r.motors)
        if n then r.mdn = math.max(1, math.min(8, n)) end
        if #d >= 9 then r.bd = ((d[9] or 0) ~= 0) and "1" or "0" else r.bd = "?" end
      end },
    { v = 1, cmd = 34, p = {},
      d = function(d)
        local n = 0
        for o = 1, #d - 3, 4 do
          local aux, st, en = d[o + 1], d[o + 2], d[o + 3]
          if aux ~= 0 or st ~= 0 or en ~= 0 then n = n + 1 end
        end
        r.modes = n .. "/" .. math.floor(#d / 4)
      end },
    { v = 1, cmd = 36, p = {},
      d = function(d)
        local v = (d[1] or 0) + (d[2] or 0) * 256 + (d[3] or 0) * 65536 + (d[4] or 0) * 16777216
        r.tele = bit32.band(v, 1024) ~= 0
        r.feat = string.format("0x%04X", v)
      end },
    { v = 2, cmd = 0x3011, p = { 99, 114, 97, 102, 116, 95, 110, 97, 109, 101 },
      d = function(d, err)
        if not d or err then r.cli = "ERR" return end
        local s = ""
        for i = 1, #d do
          local c = d[i]
          if c >= 32 and c < 127 then s = s .. string.char(c) end
        end
        if s == "" then s = "(empty)" end
        r.cli = s
      end },
  }
  probeStage = "probing..."
end

local function probeAdvance()
  if pi >= #pq then
    probeStage = "done"
    return false
  end
  pi = pi + 1
  local q = pq[pi]
  local bytes = (q.v == 2) and msp2(q.cmd, q.p) or msp1(q.cmd, q.p)
  local ok = startTx(q.v, false, q.cmd, bytes, function(d, err)
    if d then
      q.d(d, err)
      if pi >= #pq then probeStage = "done" end
    else
      probeStage = "timeout " .. pi
    end
  end)
  if not ok then pi = pi - 1 end
  if ok then probeStage = "req " .. pi .. "/" .. #pq end
  return ok
end

-- ---------------- motor page ----------------
local function zeroMotors()
  isSpin = false
  local p = {}
  for i = 1, r.mdn do
    p[#p + 1] = 232     -- 1000 & 0xFF
    p[#p + 1] = 3       -- 1000 >> 8
  end
  forceSend(1, true, 214, p)
end

local function safeToSpin()
  return armedKnown and not armed
end

local function motorSpinStart()
  if not safeToSpin() then
    msgNow(armedKnown and "BLOCKED: ARMED!" or "wait: reading status")
    return
  end
  local p = {}
  for i = 1, r.mdn do
    local on = (mSel == 0) or (mSel == i)
    local v = on and POWERS[pIdx] or 1000
    p[#p + 1] = v % 256
    p[#p + 1] = math.floor(v / 256) % 256
  end
  isSpin = true
  spinUntil = now() + SPIN_TICKS
  forceSend(1, true, 214, p)
  msgNow("spin " .. POWERS[pIdx])
end

local function setOneMotor(k, v)
  local p = {}
  for i = 1, r.mdn do
    local val = (i == k) and v or 1000
    p[#p + 1] = val % 256
    p[#p + 1] = math.floor(val / 256) % 256
  end
  forceSend(1, true, 214, p)
end

local function dshotCmd(cmds)
  local mi = (mSel == 0) and 255 or (mSel - 1)
  local p = { 1, mi, #cmds }
  for i = 1, #cmds do p[#p + 1] = cmds[i] end
  return send2(0x3003, p, function() end, true)
end

local function doBeep()
  if dshotCmd({ 1 }) then msgNow("beep sent") else msgNow("busy") end
end

local function doDir(reverse)
  if mSel == 0 then msgNow("pick a single motor") return end
  local dirCmd = reverse and 8 or 7
  if dshotCmd({ dirCmd, 12 }) then
    msgNow(reverse and "REV sent+save" or "NORM sent+save")
  end
end

local function parseStatus(d)
  if not d or #d < 10 then return end
  local fl = (d[7] or 0) + (d[8] or 0) * 256 + (d[9] or 0) * 65536 + (d[10] or 0) * 16777216
  armed = (fl % 2) == 1
  armedKnown = true
end

local function parseTele(d)
  if not d or #d < 2 then return end
  local n = d[1] or 0
  local t = { rpm = {}, err = {}, temp = {} }
  for i = 1, n do
    local b = 2 + (i - 1) * 13
    if b + 12 <= #d then
      t.rpm[i] = (d[b] or 0) + (d[b + 1] or 0) * 256 + (d[b + 2] or 0) * 65536 + (d[b + 3] or 0) * 16777216
      t.err[i] = ((d[b + 4] or 0) + (d[b + 5] or 0) * 256) / 100
      t.temp[i] = d[b + 6] or 0
    end
  end
  tele = t
end

local function motorEnter()
  focus = 1
  tele = nil
  tStatus = 0
  tTele = 0
  confirmFocus = nil
  armedKnown = false
end

local function motorKey(event)
  if event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT
      or event == EVT_VIRTUAL_INC or event == EVT_VIRTUAL_INC_REPT then
    focus = (focus % 6) + 1
    return
  elseif event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT
      or event == EVT_VIRTUAL_DEC or event == EVT_VIRTUAL_DEC_REPT then
    focus = ((focus - 2) % 6) + 1
    return
  elseif event ~= EVT_VIRTUAL_ENTER then
    return
  end

  if focus == 1 then
    if mSel == 0 then mSel = 1 elseif mSel >= r.mdn then mSel = 0 else mSel = mSel + 1 end
  elseif focus == 2 then
    pIdx = (pIdx % #POWERS) + 1
  elseif focus == 3 then
    if isSpin then zeroMotors() msgNow("stop") else motorSpinStart() end
  elseif focus == 4 then
    doBeep()
  elseif focus == 5 or focus == 6 then
    if confirmFocus == focus and now() <= confirmUntil then
      confirmFocus = nil
      doDir(focus == 5)
    else
      confirmFocus = focus
      confirmUntil = now() + CONFIRM_TICKS
      msgNow("press ENTER again")
    end
  end
end

-- ---------------- map page ----------------
local function mixerName()
  if not mixMode then return "?" end
  if mixMode == 3 then return "QUADX" end
  if mixMode == 26 then return "QUADX1234" end
  return "mix" .. tostring(mixMode)
end

local function targetCorners()
  if mixMode == 3 then return { 4, 2, 3, 1 } end      -- M1 RR, M2 FR, M3 RL, M4 FL
  if mixMode == 26 then return { 1, 2, 4, 3 } end     -- M1 FL, M2 FR, M3 RR, M4 RL
  return nil
end

local function layoutTop()
  if mixMode == 3 then return "M4   M2" end
  if mixMode == 26 then return "M1   M2" end
  return "?    ?"
end

local function layoutBot()
  if mixMode == 3 then return "M3   M1" end
  if mixMode == 26 then return "M4   M3" end
  return "?    ?"
end

local function mapStr(m)
  if not m then return "-" end
  local s = ""
  for i = 1, r.mdn do
    if i > 1 then s = s .. " " end
    s = s .. tostring((m[i] or 0) + 1)
  end
  return s
end

local function mapEnter()
  mixMode, mixRev, mapCur = nil, nil, nil
  mapInitPhase = 1
  tStatus = 0
  armedKnown = false
  wizActive = false
  wizNew = nil
  wizConfirm = 0
  wizAns = {}
end

local function spinStep()
  if wizStep > r.mdn then return end
  setOneMotor(wizStep, WIZPWR)
  isSpin = true
  spinUntil = now() + WIZ_SPIN_TICKS
end

local function computeWiz()
  if r.mdn ~= 4 then return nil end
  local seen, pinAt = {}, {}
  for k = 1, r.mdn do
    local c = wizAns[k]
    if not c or seen[c] then return nil end
    seen[c] = true
    pinAt[c] = mapCur[k]
    if pinAt[c] == nil then return nil end
  end
  local tgt = targetCorners()
  if not tgt then return nil end
  local new, vs = {}, {}
  for k = 1, r.mdn do
    local v = pinAt[tgt[k]]
    if v == nil or vs[v] then return nil end
    vs[v] = true
    new[k] = v
  end
  return new
end

local function startWizard()
  if not safeToSpin() then
    msgNow(armedKnown and "BLOCKED: ARMED!" or "wait: reading status")
    return
  end
  if r.mdn ~= 4 then msgNow("4 motors only") return end
  if not targetCorners() then msgNow("mixer not supported") return end
  if not (mapCur and mapCur[1] ~= nil) then msgNow("map not read yet") return end
  wizActive = true
  wizStep = 1
  wizAns = {}
  wizCornerSel = 1
  wizNew = nil
  wizConfirm = 0
  spinStep()
end

local function saveMap()
  if not wizNew then wizActive = false return end
  local p = { r.mdn }
  for i = 1, r.mdn do p[#p + 1] = wizNew[i] end
  local ok = send2(0x3002, p, function(d)
    if d then
      send1w(250, {}, function(d2)
        mapCur = wizNew
        wizActive = false
        wizNew = nil
        if d2 then msgNow("map saved") else msgNow("map set, EEPROM?") end
      end)
    else
      msgNow("map write failed")
    end
  end, true)
  if not ok then msgNow("busy, try again") end
  wizConfirm = 0
end

local function mapKey(event)
  local nxt = (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT
               or event == EVT_VIRTUAL_INC or event == EVT_VIRTUAL_INC_REPT)
  local prv = (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT
               or event == EVT_VIRTUAL_DEC or event == EVT_VIRTUAL_DEC_REPT)
  if not wizActive then
    if event == EVT_VIRTUAL_ENTER then startWizard() end
    return
  end
  if wizNew then
    if event == EVT_VIRTUAL_ENTER then
      if wizConfirm >= 1 then
        saveMap()
      else
        wizConfirm = 1
        msgNow("ENTER again to SAVE!")
      end
    end
    return
  end
  if nxt then
    wizCornerSel = (wizCornerSel % 4) + 1
  elseif prv then
    wizCornerSel = ((wizCornerSel - 2) % 4) + 1
  elseif event == EVT_VIRTUAL_ENTER then
    wizAns[wizStep] = wizCornerSel
    if wizStep < r.mdn then
      wizStep = wizStep + 1
      spinStep()
    else
      wizNew = computeWiz()
      if not wizNew then
        wizActive = false
        msgNow("bad corners, retry")
      else
        wizConfirm = 0
      end
    end
  end
end

local pageKey, modesEnter


local function enterPage(p)
  if p == page then return end
  if page == 2 or page == 3 or page == 4 then zeroMotors() end
  wizActive = false
  wizNew = nil
  wizConfirm = 0
  mw = 0
  mwConfirm = 0
  page = p
  if page == 2 then
    motorEnter()
  elseif page == 3 then
    mapEnter()
  elseif page == 4 then
    modesEnter()
  end
end

-- ---------------- modes page ----------------
local function modeUsed(sl)
  return sl ~= nil and (sl.aux ~= 0 or sl.st ~= 0 or sl.en ~= 0)
end

local function boxNameById(id)
  if not boxList then return "?" end
  for i = 1, #boxList do
    if boxList[i].id == id then return boxList[i].name end
  end
  return "#" .. tostring(id)
end

local function parseNames(str)
  local out = {}
  local cur = ""
  for i = 1, #str do
    local c = string.sub(str, i, i)
    if c == ";" then
      out[#out + 1] = cur
      cur = ""
    else
      cur = cur .. c
    end
  end
  if #cur > 0 then out[#out + 1] = cur end
  return out
end

modesEnter = function()
  mr, boxList, namesStr = nil, nil, nil
  modesPhase = 1
  msel = 1
  mw = 0
  mwConfirm = 0
  tStatus = 0
  armedKnown = false
end

local function vToUs(v)
  return 1500 + v * 0.5
end

local function usToStep(us)
  local st = math.floor((us - 900) / 25 + 0.5)
  if st < 0 then st = 0 elseif st > 48 then st = 48 end
  return st
end

local function captureBest()
  local bi, bs = 0, 0
  if not mwMn or not mwMx then return 0, 0 end
  for k = 1, 12 do
    local sp = (mwMx[k] or 0) - (mwMn[k] or 0)
    if sp > bs then bs = sp bi = k end
  end
  return bi, bs
end

local function sampleChans()
  if not mwMn or not mwMx then return end
  for k = 1, 12 do
    local v = getValue("ch" .. (k + 4))
    if type(v) == "number" then
      if not mwMn[k] or v < mwMn[k] then mwMn[k] = v end
      if not mwMx[k] or v > mwMx[k] then mwMx[k] = v end
    end
  end
end

local function modeCount()
  local n = 0
  if mr then
    for i = 1, 20 do if modeUsed(mr[i]) then n = n + 1 end end
  end
  return n
end

local function modesKey(event)
  local nxt = (event == EVT_VIRTUAL_NEXT or event == EVT_VIRTUAL_NEXT_REPT
               or event == EVT_VIRTUAL_INC or event == EVT_VIRTUAL_INC_REPT)
  local prv = (event == EVT_VIRTUAL_PREV or event == EVT_VIRTUAL_PREV_REPT
               or event == EVT_VIRTUAL_DEC or event == EVT_VIRTUAL_DEC_REPT)
  if mw == 0 then
    if nxt then
      msel = (msel % 20) + 1
    elseif prv then
      msel = ((msel - 2) % 20) + 1
    elseif event == EVT_VIRTUAL_ENTER then
      if not mr then msgNow("modes not read") return end
      if not boxList or #boxList == 0 then msgNow("names not read") return end
      mwMode = 1
      local curp = mr[msel] and mr[msel].perm
      for i = 1, #boxList do
        if boxList[i].id == curp then mwMode = i break end
      end
      mw = 1
    end
    return
  end
  if mw == 1 then
    if nxt then
      mwMode = (mwMode % #boxList) + 1
    elseif prv then
      mwMode = ((mwMode - 2) % #boxList) + 1
    elseif event == EVT_VIRTUAL_ENTER then
      mwMn, mwMx = {}, {}
      mwChan = 0
      mw = 2
    end
    return
  end
  if mw == 2 then
    if event == EVT_VIRTUAL_ENTER then
      local bi, sp = captureBest()
      if bi == 0 or sp < 100 then msgNow("move the switch more") return end
      local v = getValue("ch" .. (bi + 4))
      if type(v) ~= "number" then v = 0 end
      local mid = ((mwMn[bi] or 0) + (mwMx[bi] or 0)) / 2
      local sm = usToStep(vToUs(mid))
      if v >= mid then
        mwSt = sm; mwEn = 48
      else
        mwSt = 0; mwEn = sm
      end
      if mwEn - mwSt < 4 then
        mwSt, mwEn = 0, 48
      end
      mwChan = bi
      mwConfirm = 0
      mw = 3
    end
    return
  end
  if mw == 3 then
    if event == EVT_VIRTUAL_ENTER then
      if mwConfirm >= 1 then
        local perm = boxList[mwMode].id
        local aux = mwChan - 1
        local payload = { msel - 1, perm, aux, mwSt, mwEn }
        later = nil
        mw = 0
        mwConfirm = 0
        local ok = send1w(35, payload, function(d)
          if d then
            send1w(250, {}, function(d2)
              modesPhase = 1
              msgNow(d2 and "slot saved" or "slot set (EEPROM?)")
            end)
          else
            msgNow("write failed")
          end
        end)
        if ok then msgNow("saving...") else msgNow("busy, retry") end
      else
        mwConfirm = 1
        msgNow("ENTER again to SAVE!")
      end
    end
    return
  end
end

pageKey = function(event)
  if page == 2 then
    motorKey(event)
  elseif page == 3 then
    mapKey(event)
  elseif page == 4 then
    modesKey(event)
  end
end

-- ---------------- draw ----------------
local function drawProbe()
  lcd.clear()
  lcd.drawText(0, 0, "ETX " .. trim(r.etx, 14), SMLSIZE)
  lcd.drawText(0, 7, "API " .. r.api .. " " .. r.variant .. " " .. r.ver, SMLSIZE)
  lcd.drawText(0, 14, "Mot " .. r.motors .. " " .. r.proto .. " bd:" .. r.bd, SMLSIZE)
  lcd.drawText(0, 21, "Mod " .. r.modes .. "  F " .. r.feat, SMLSIZE)
  local tel = "?"
  if r.tele == true then tel = "on" elseif r.tele == false then tel = "off" end
  lcd.drawText(0, 28, "TELE:" .. tel .. " " .. trim(r.cli, 20), SMLSIZE)
  lcd.drawText(0, 35, trim(probeStage, 30), SMLSIZE)
  lcd.drawText(0, 56, "PAGE> next  ENT=probe", SMLSIZE)
end

local function motorName()
  if mSel == 0 then return "ALL" end
  return "M" .. mSel
end

local function row(ix, y, txt)
  lcd.drawText(0, y, (focus == ix and ">" or " ") .. txt, SMLSIZE)
end

local function drawMotor()
  lcd.clear()
  local st
  if not armedKnown then st = "?"
  elseif armed then st = "ARMED!" else st = "no" end
  lcd.drawText(0, 0, "MOTOR  armed:" .. st, SMLSIZE)

  row(1, 7, "Motor: " .. motorName())
  row(2, 14, "Pwr: " .. POWERS[pIdx])
  row(3, 21, isSpin and "STOP" or "SPIN 3s")
  row(4, 28, "Beep" .. (mSel == 0 and " all" or ""))
  row(5, 35, "Dir->REV")
  row(6, 42, "Dir->NORM")

  local rl = "RPM -"
  if tele and tele.rpm and tele.rpm[1] then
    if mSel == 0 then
      rl = "R"
      for i = 1, r.mdn do rl = rl .. " " .. tostring(tele.rpm[i] or 0) end
    else
      local i = mSel
      rl = "RPM " .. tostring(tele.rpm[i] or 0)
           .. " e" .. tostring(tele.err and tele.err[i] or 0)
           .. "% " .. tostring(tele.temp and tele.temp[i] or 0) .. "C"
    end
  end
  lcd.drawText(0, 49, rl, SMLSIZE)

  local hl
  if now() < msgUntil then hl = msg else hl = "PAGE> map  EXIT back" end
  lcd.drawText(0, 56, trim(hl, 30), SMLSIZE)
end

local function drawMap()
  lcd.clear()
  if wizActive then
    if wizNew then
      lcd.drawText(0, 0, "WIZ confirm", SMLSIZE)
      lcd.drawText(0, 7, " old " .. mapStr(mapCur), SMLSIZE)
      lcd.drawText(0, 14, " new " .. mapStr(wizNew), SMLSIZE)
      local cf = "ENT=save (1/2)"
      if wizConfirm >= 1 then cf = "ENT=save (2/2)" end
      lcd.drawText(0, 21, cf, SMLSIZE)
      local hl = (now() < msgUntil) and msg or "EXIT=abort, no change"
      lcd.drawText(0, 28, trim(hl, 30), SMLSIZE)
    else
      lcd.drawText(0, 0, "WIZ " .. wizStep .. "/" .. r.mdn .. "  M" .. wizStep
                       .. (isSpin and " spin" or ""), SMLSIZE)
      lcd.drawText(0, 7, "FRONT  " .. layoutTop(), SMLSIZE)
      lcd.drawText(0, 14, "BACK   " .. layoutBot(), SMLSIZE)
      lcd.drawText(0, 21, "Where did M" .. wizStep .. " spin?", SMLSIZE)
      local cs = ""
      for i = 1, 4 do
        cs = cs .. (i == wizCornerSel and ">" or " ") .. CORNERS[i] .. " "
      end
      lcd.drawText(0, 28, cs, SMLSIZE)
      lcd.drawText(0, 35, "map " .. mapStr(mapCur), SMLSIZE)
      local hl = (now() < msgUntil) and msg or "dial=corner ENT=set"
      lcd.drawText(0, 42, trim(hl, 30), SMLSIZE)
    end
    lcd.drawText(0, 56, "EXIT=abort", SMLSIZE)
    return
  end

  lcd.drawText(0, 0, "MAP " .. mixerName() .. " yaw:" .. tostring(mixRev or "?"), SMLSIZE)
  lcd.drawText(0, 7, "FRONT  " .. layoutTop(), SMLSIZE)
  lcd.drawText(0, 14, "BACK   " .. layoutBot(), SMLSIZE)
  lcd.drawText(0, 21, "map " .. mapStr(mapCur), SMLSIZE)
  lcd.drawText(0, 35, ">Wizard (re-map)", SMLSIZE)
  local hl = (now() < msgUntil) and msg or "PAGE> info  EXIT back"
  lcd.drawText(0, 42, trim(hl, 30), SMLSIZE)
  lcd.drawText(0, 56, "ENT=wizard", SMLSIZE)
end

local function drawModes()
  lcd.clear()
  if mw == 1 then
    lcd.drawText(0, 0, "WIZ slot " .. msel .. ": mode", SMLSIZE)
    for j = -2, 2 do
      local i = mwMode + j
      if i >= 1 and i <= #boxList then
        lcd.drawText(0, 7 + (j + 2) * 7, (i == mwMode and ">" or " ") .. trim(boxList[i].name, 14), SMLSIZE)
      end
    end
    lcd.drawText(0, 56, "dial=mode  ENT=next", SMLSIZE)
    return
  end
  if mw == 2 then
    lcd.drawText(0, 0, "WIZ " .. trim(boxList[mwMode].name, 12), SMLSIZE)
    lcd.drawText(0, 7, "Toggle the switch", SMLSIZE)
    lcd.drawText(0, 14, "a few times, leave", SMLSIZE)
    lcd.drawText(0, 21, "it ON, press ENTER", SMLSIZE)
    local bi, sp = captureBest()
    if bi > 0 then
      local v = getValue("ch" .. (bi + 4))
      if type(v) ~= "number" then v = 0 end
      lcd.drawText(0, 28, "AUX" .. bi .. " v=" .. tostring(math.floor(v)) .. " sp=" .. tostring(math.floor(sp)), SMLSIZE)
    else
      lcd.drawText(0, 28, "move a switch...", SMLSIZE)
    end
    lcd.drawText(0, 56, "ENT=capture EXIT=abort", SMLSIZE)
    return
  end
  if mw == 3 then
    lcd.drawText(0, 0, "slot " .. msel .. " " .. trim(boxList[mwMode].name, 10), SMLSIZE)
    lcd.drawText(0, 7, "AUX" .. mwChan .. "  steps " .. mwSt .. "-" .. mwEn, SMLSIZE)
    local old = mr and mr[msel]
    if modeUsed(old) then
      lcd.drawText(0, 14, "old AUX" .. (old.aux + 1) .. " " .. old.st .. "-" .. old.en, SMLSIZE)
    else
      lcd.drawText(0, 14, "old: (empty)", SMLSIZE)
    end
    lcd.drawText(0, 21, mwConfirm >= 1 and "ENT=save (2/2)" or "ENT=save (1/2)", SMLSIZE)
    local hl = (now() < msgUntil) and msg or "EXIT=abort"
    lcd.drawText(0, 28, trim(hl, 30), SMLSIZE)
    lcd.drawText(0, 56, "ENT=confirm", SMLSIZE)
    return
  end
  lcd.drawText(0, 0, "MODES " .. modeCount() .. "/20", SMLSIZE)
  for j = -2, 2 do
    local i = msel + j
    if i >= 1 and i <= 20 then
      local sl = mr and mr[i]
      local txt
      if modeUsed(sl) then
        txt = string.format("%02d %-5s AUX%d %d-%d", i, trim(boxNameById(sl.perm), 5), sl.aux + 1, sl.st, sl.en)
      else
        txt = string.format("%02d (empty)", i)
      end
      if #txt > 26 then txt = trim(txt, 26) end
      lcd.drawText(0, 7 + (j + 2) * 7, (i == msel and ">" or " ") .. txt, SMLSIZE)
    end
  end
  local hl = (now() < msgUntil) and msg or "dial=slot ENT=edit"
  lcd.drawText(0, 56, trim(hl, 28), SMLSIZE)
end

-- ---------------- lifecycle ----------------
function init()
  probeReset()
  page = 1
  if crossfireTelemetryPush() == nil then
    probeStage = "NO CRSF/ELRS MODULE!"
    pq = {}
  else
    zeroMotors()   -- safety: make sure motors are at 1000 on start
  end
end

function run(event, touchState)
  if event == EVT_VIRTUAL_EXIT then
    if page == 2 then
      zeroMotors()
      page = 1
      return 0
    elseif page == 3 or page == 4 then
      wizActive = false
      wizNew = nil
      mw = 0
      mwConfirm = 0
      zeroMotors()
      page = 1
      return 0
    end
    return 1
  end

  if event == EVT_VIRTUAL_NEXT_PAGE then
    enterPage((page % 4) + 1)
  elseif event == EVT_VIRTUAL_PREV_PAGE then
    enterPage(((page - 2) % 4) + 1)
  elseif page == 1 then
    if event == EVT_VIRTUAL_ENTER then
      probeReset()
    end
  elseif event ~= 0 and event ~= nil then
    if event == EVT_VIRTUAL_ENTER and busy() then
      later = event
    else
      pageKey(event)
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

  if page == 4 and mw == 2 then
    sampleChans()
  end

  -- spin watchdog
  if isSpin then
    if (armedKnown and armed) or now() >= spinUntil then
      zeroMotors()
      if wizActive and armedKnown and armed then
        wizActive = false
        wizNew = nil
        msgNow("ARMED - wizard aborted")
      end
    end
  end

  if not busy() then
    if later ~= nil then
      local ev = later
      later = nil
      pageKey(ev)
    end
    if not busy() then
      if page == 1 then
        if pi < #pq then probeAdvance() end
      else
        local t = now()
        if page == 3 and mapInitPhase < 3 then
          if mapInitPhase == 1 then
            if send1(42, {}, function(d)
                 if d and #d >= 2 then mixMode = d[1]; mixRev = d[2] end
               end) then
              mapInitPhase = 2
            end
          elseif mapInitPhase == 2 then
            if send2(0x3001, {}, function(d)
                 if d and #d >= 1 + r.mdn then
                   local m = {}
                   for i = 1, r.mdn do m[i] = d[1 + i] end
                   mapCur = m
                 end
               end, false) then
              mapInitPhase = 3
            end
          end
        elseif page == 4 and modesPhase < 4 then
          if modesPhase == 1 then
            if send1(34, {}, function(d)
                 if d and #d >= 80 then
                   local m = {}
                   for sl = 1, 20 do
                     local o = (sl - 1) * 4
                     m[sl] = { perm = d[o + 1] or 0, aux = d[o + 2] or 0,
                               st = d[o + 3] or 0, en = d[o + 4] or 0 }
                   end
                   mr = m
                 end
               end) then
              modesPhase = 2
            end
          elseif modesPhase == 2 then
            if send1(116, {}, function(d)
                 if d then
                   local s2 = ""
                   for i = 1, #d do
                     local c = d[i]
                     if c >= 32 and c < 127 then s2 = s2 .. string.char(c) end
                   end
                   namesStr = s2
                 end
               end) then
              modesPhase = 3
            end
          elseif modesPhase == 3 then
            if send1(119, {}, function(d)
                 if d and namesStr then
                   local names = parseNames(namesStr)
                   local bl = {}
                   for i = 1, math.min(#names, #d) do
                     bl[i] = { id = d[i], name = names[i] }
                   end
                   boxList = bl
                 end
               end) then
              modesPhase = 4
            end
          end
        elseif t >= tStatus then
          if send1(150, {}, function(d) parseStatus(d) end) then
            tStatus = t + 100
          end
        elseif page == 2 and t >= tTele then
          if send1(139, {}, function(d) parseTele(d) end) then
            tTele = t + 40
          end
        end
      end
    end
  end

  if page == 1 then
    drawProbe()
  elseif page == 2 then
    drawMotor()
  elseif page == 3 then
    drawMap()
  else
    drawModes()
  end
  return 0
end

function exit()
end

return { init = init, run = run, exit = exit }
