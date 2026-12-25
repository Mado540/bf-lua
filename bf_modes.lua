-- bf_modes.lua  v1  (Betaflight MODES editor — arm switch & flight modes)
-- EdgeTX 2.10.x (128x64 mono tested on RadioMaster Boxer; layout adapts to 212x64 / 480x272 colour)
-- Separate tool (bf_probe.lua handles info/motor/map). Uses 20 mode-range slots.
-- WRITES: MSP_SET_MODE_RANGE (35) + MSP_EEPROM_WRITE (250) after double confirm.

local A_BF, A_RAD = 0xC8, 0xEA
local FT_REQ, FT_RSP, FT_WR = 0x7A, 0x7B, 0x7C
local CHUNK = 7
local TMO = 150

-- ---------------- layout ----------------
local W = LCD_W or 128
local H = LCD_H or 64
local COL = lcd.RGB ~= nil
local FONT = COL and MIDSIZE or SMLSIZE
local DRAW = FONT
local function sizeText(s, f)
  if lcd.sizeText then
    local w, h = lcd.sizeText(tostring(s), f or FONT)
    if w then return w, h or 8 end
  end
  return #tostring(s) * 5, 7
end
local _, FH = sizeText("Ag", FONT)
local LINE = COL and (FH + 1) or 7
local BOT = H - LINE
local DOT = sizeText("..", FONT)
local function fit(s, maxw)
  s = tostring(s)
  if maxw == nil then maxw = W - 2 end
  if sizeText(s, FONT) <= maxw then return s end
  local lo, hi, best = 0, #s, 0
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if sizeText(string.sub(s, 1, mid), FONT) + DOT <= maxw then
      best = mid; lo = mid + 1
    else
      hi = mid - 1
    end
  end
  if best <= 0 then return "" end
  return string.sub(s, 1, best) .. ".."
end
local function dtext(x, y, s, f)
  lcd.drawText(x, y, fit(s, W - x - 2), DRAW)
end

-- transport state
local txB, txPos, txCrc, txBusy, txSeq, txFT
txPos, txCrc, txBusy, txSeq = 1, 0, false, 0
local expCmd
local awaiting, waitStart = false, 0
local rxBuf, rxSize, rxStarted, rxErr
local cb

-- state
local mr                 -- 20 slots: {perm=, aux=, st=, en=}
local boxList            -- array of {id=, name=}
local namesStr
local phase = 1          -- 1=read 34, 2=read 116, 3=read 119, 4=done
local msel = 1
local mw = 0             -- 0=list, 1=mode select, 2=capture, 3=confirm
local mwMode = 1
local mwMn, mwMx
local mwChan = 0
local mwSt, mwEn = 0, 48
local mwConfirm = 0
local armed, armedKnown = true, false
local armDis = 0
local tStatus = 0
local msg, msgUntil = "", 0
local later = nil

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

-- modes logic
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

local function vToUs(v)
  return 1500 + v / 2
end

local function usToStep(us)
  local st = math.floor((us - 900) / 25 + 1 / 2)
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

local function modeNameAt(i)
  if boxList and i >= 1 and i <= #boxList then return boxList[i].name end
  return "(clear)"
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
      if not (armedKnown and not armed) then
        msgNow(armedKnown and "BLOCKED: ARMED!" or "wait: status")
        return
      end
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
    local total = #boxList + 1
    if nxt then
      mwMode = (mwMode % total) + 1
    elseif prv then
      mwMode = ((mwMode - 2) % total) + 1
    elseif event == EVT_VIRTUAL_ENTER then
      if mwMode > #boxList then
        mwSt, mwEn = 0, 0
        mwChan = 0
        mwConfirm = 0
        mw = 3
      else
        mwMn, mwMx = {}, {}
        mwChan = 0
        mw = 2
      end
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
        local payload
        if mwMode > #boxList then
          payload = { msel - 1, 0, 0, 0, 0 }
        else
          payload = { msel - 1, boxList[mwMode].id, mwChan - 1, mwSt, mwEn }
        end
        later = nil
        mw = 0
        mwConfirm = 0
        local ok = send1w(35, payload, function(d)
          if d then
            send1w(250, {}, function(d2)
              phase = 1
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

local DISN = { "NOGYRO", "FAILSAFE", "RXFAIL", "NOTDISARM", "BOXFAIL", "RUNAWAY",
  "CRASH", "THROT", "ANGLE", "GRACE", "NOPREARM", "LOAD", "CALIB", "CLI", "CMS",
  "BST", "MSP", "PARALYZE", "GPS", "RESC", "DSHTLM", "REBOOT", "BITBANG", "ACCCAL",
  "MOTPROTO", "CRASHFLIP", "ALTHOLD", "POSHOLD", "AUTO", "ARMSW" }

local function disStr(dis)
  if not dis or dis == 0 then return "" end
  local out = ""
  local p = 1
  for i = 1, 30 do
    if math.floor(dis / p) % 2 == 1 then
      local n = DISN[i]
      if #out + #n + 1 <= 26 then
        if #out > 0 then out = out .. " " end
        out = out .. n
      end
    end
    p = p * 2
  end
  if #out == 0 then return "dis:?" end
  return "dis:" .. out
end

-- draw
local function draw()
  lcd.clear()
  if mw == 1 then
    dtext(0, 0, "WIZ slot " .. msel .. ": mode")
    for j = -2, 2 do
      local i = mwMode + j
      if i >= 1 and i <= #boxList + 1 then
        dtext(0, (j + 3) * LINE, (i == mwMode and ">" or " ") .. trim(modeNameAt(i), 14))
      end
    end
    dtext(0, BOT, "dial=mode  ENT=next")
    return
  end
  if mw == 2 then
    dtext(0, 0, "WIZ " .. trim(boxList[mwMode].name, 12))
    dtext(0, LINE, "Toggle the switch")
    dtext(0, 2 * LINE, "a few times, leave")
    dtext(0, 3 * LINE, "it ON, press ENTER")
    local bi, sp = captureBest()
    if bi > 0 then
      local v = getValue("ch" .. (bi + 4))
      if type(v) ~= "number" then v = 0 end
      dtext(0, 4 * LINE, "AUX" .. bi .. " v=" .. tostring(math.floor(v)) .. " sp=" .. tostring(math.floor(sp)))
    else
      dtext(0, 4 * LINE, "move a switch...")
    end
    dtext(0, BOT, "ENT=capture EXIT=abort")
    return
  end
  if mw == 3 then
    dtext(0, 0, "slot " .. msel .. " " .. trim(modeNameAt(mwMode), 10))
    if mwMode > #boxList then
      dtext(0, LINE, "clear slot (empty)")
    else
      dtext(0, LINE, "AUX" .. mwChan .. "  steps " .. mwSt .. "-" .. mwEn)
    end
    local old = mr and mr[msel]
    if modeUsed(old) then
      dtext(0, 2 * LINE, "old AUX" .. (old.aux + 1) .. " " .. old.st .. "-" .. old.en)
    else
      dtext(0, 2 * LINE, "old: (empty)")
    end
    dtext(0, 3 * LINE, mwConfirm >= 1 and "ENT=save (2/2)" or "ENT=save (1/2)")
    local hl = (now() < msgUntil) and msg or "EXIT=abort"
    dtext(0, 4 * LINE, trim(hl, 30))
    dtext(0, BOT, "ENT=confirm")
    return
  end
  dtext(0, 0, "MODES " .. modeCount() .. "/20")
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
      dtext(0, (j + 3) * LINE, (i == msel and ">" or " ") .. txt)
    end
  end
  dtext(0, 6 * LINE, trim(disStr(armDis), 30))
  local hl = (now() < msgUntil) and msg or "dial=slot ENT=edit"
  dtext(0, BOT, trim(hl, 28))
end

function init()
  mr, boxList, namesStr = nil, nil, nil
  phase = 1
  msel = 1
  mw = 0
  mwConfirm = 0
  tStatus = 0
  armedKnown = false
  if crossfireTelemetryPush() == nil then
    msgNow("NO CRSF/ELRS MODULE!")
    phase = 99
  end
end

function run(event, touchState)
  if event == EVT_VIRTUAL_EXIT then
    if mw ~= 0 then mw = 0; mwConfirm = 0; return 0 end
    return 1
  end

  if event ~= 0 and event ~= nil then
    if event == EVT_VIRTUAL_ENTER and busy() then
      later = event
    else
      modesKey(event)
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

  if mw == 2 then
    sampleChans()
  end

  if not busy() then
    if later ~= nil then
      local ev = later
      later = nil
      modesKey(ev)
    end
    if not busy() then
      local t = now()
      if phase == 1 then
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
          phase = 2
        end
      elseif phase == 2 then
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
          phase = 3
        end
      elseif phase == 3 then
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
          phase = 4
        end
      elseif phase == 4 and t >= tStatus then
        if send1(150, {}, function(d)
             if d and #d >= 10 then
               local fl = (d[7] or 0) + (d[8] or 0) * 256 + (d[9] or 0) * 65536 + (d[10] or 0) * 16777216
               armed = (fl % 2) == 1
               armedKnown = true
               local bc = d[16] or 0
               local b = 18 + bc
               if d[b + 3] then
                 armDis = (d[b] or 0) + (d[b + 1] or 0) * 256 + (d[b + 2] or 0) * 65536 + (d[b + 3] or 0) * 16777216
               end
             end
           end) then
          tStatus = t + 100
        end
      end
    end
  end

  draw()
  return 0
end

function exit()
end

return { init = init, run = run, exit = exit }
