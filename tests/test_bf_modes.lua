-- test_bf_modes.lua — offline harness for bf_modes.lua (lupa / Lua 5.4)
-- Runs the whole scenario on three screen profiles and checks text bboxes.
bit32 = {
  band = function(a, b) return a & b end,
  bxor = function(a, b) return a ~ b end,
  bor  = function(a, b) return a | b end,
}

EVT_VIRTUAL_EXIT = 101
EVT_VIRTUAL_ENTER = 102
EVT_VIRTUAL_NEXT_PAGE = 103
EVT_VIRTUAL_PREV_PAGE = 104
EVT_VIRTUAL_NEXT = 105
EVT_VIRTUAL_PREV = 106
EVT_VIRTUAL_INC = 107
EVT_VIRTUAL_DEC = 108

local PROFILES = {
  { name = "128x64 mono",  W = 128, H = 64,  color = false, chw = 5, lh = 7 },
  { name = "212x64 mono",  W = 212, H = 64,  color = false, chw = 5, lh = 7 },
  { name = "480x272 color", W = 480, H = 272, color = true, chw = 13, lh = 29 },
}

local function runProfile(P)
  local screen, geo, flagErr = {}, {}, 0
  LCD_W, LCD_H = P.W, P.H
  SMLSIZE = P.color and 0x300 or 0x200
  MIDSIZE = 0x400
  lcd = {
    clear = function() screen = {} end,
    drawText = function(x, y, s, f)
      x, y, s = tonumber(x) or 0, tonumber(y) or 0, tostring(s)
      local w, h = #s * P.chw, P.lh
      if x < 0 or y < 0 or x + w > P.W or y + h > P.H then
        geo[#geo + 1] = string.format("out of bounds: x=%d y=%d w=%d h=%d %dx%d %q",
                                      x, y, w, h, P.W, P.H, s)
      end
      for _, o in ipairs(screen) do
        if x < o.x + o.w and o.x < x + w and y < o.y + o.h and o.y < y + h then
          geo[#geo + 1] = string.format("overlap: %q vs %q", s, o.s)
          break
        end
      end
      if f ~= (P.color and 0x400 or 0x200) then flagErr = flagErr + 1 end
      screen[#screen + 1] = { x = x, y = y, w = w, h = h, s = s, f = f }
    end,
  }
  if P.color then
    lcd.RGB = function(r, g, b)
      return 0x8000 + (tonumber(r) or 0) * 65536 + (tonumber(g) or 0) * 256 + (tonumber(b) or 0)
    end
    lcd.sizeText = function(s, f)
      s = tostring(s)
      return #s * P.chw, P.lh
    end
  else
    lcd.RGB = nil
    lcd.sizeText = nil
  end

  local function screenText()
    local t = {}
    for _, l in ipairs(screen) do t[#t + 1] = l.s end
    return table.concat(t, " | ")
  end
  local function has(sub)
    return string.find(screenText(), sub, 1, true) ~= nil
  end

  CHVALS = {}
  function getValue(name)
    local n = tonumber(string.match(tostring(name), "^ch(%d+)$"))
    if not n then return 0 end
    return CHVALS[n] or 0
  end

  local nowTick = 0
  function getTime() return nowTick end
  function getVersion() return "2.10.4" end

  local FC = {
    modeRanges = { { 0, 0, 16, 48 }, { 1, 1, 8, 24 }, { 37, 1, 32, 48 } },
    armed = false,
    eeprom = 0,
    tinyLast = true, -- BOXNAMES reply ends with a 1-byte CRSF chunk (as real FC can)
  }
  local toRadio = {}
  local rxCur, rxTotal, rxSawStart = {}, nil, false
  local replySeq = 0

  local function pushReply(cmd, payload)
    if FC.drop116 and cmd == 116 and FC.drop116 > 0 then
      FC.drop116 = FC.drop116 - 1
      return
    end
    local hdr = {}
    local size = #payload
    if size < 255 then
      hdr = { size, cmd }
    else
      hdr = { 255, cmd, size % 256, math.floor(size / 256) % 256 }
    end
    local body = {}
    for i = 1, #hdr do body[#body + 1] = hdr[i] end
    for i = 1, #payload do body[#body + 1] = payload[i] end
    local CH = 20
    local pos = 1
    local first = true
    local fi = 0
    while pos <= #body do
      local rem = #body - pos + 1
      local take = math.min(CH, rem)
      if FC.tinyLast and cmd == 116 and take == rem and take > 1 then
        take = take - 1
      end
      local chunk = {}
      for i = pos, pos + take - 1 do chunk[#chunk + 1] = body[i] end
      local status = (replySeq % 16) + 32 + (first and 16 or 0)
      replySeq = replySeq + 1
      local frame = { 0xEA, 0xC8, status }
      for i = 1, #chunk do frame[#frame + 1] = chunk[i] end
      local at = 0
      if FC.gap116 and cmd == 116 and fi > 0 then at = nowTick + fi * FC.gap116 end
      toRadio[#toRadio + 1] = { cmd = 0x7B, data = frame, at = at }
      pos = pos + take
      first = false
      fi = fi + 1
    end
  end

  local function handleRequest(cmd, p)
    if cmd == 34 then
      local d = {}
      for s = 1, 20 do
        local sl = FC.modeRanges[s] or { 0, 0, 0, 0 }
        d[#d + 1] = sl[1]; d[#d + 1] = sl[2]; d[#d + 1] = sl[3]; d[#d + 1] = sl[4]
      end
      pushReply(cmd, d)
    elseif cmd == 116 then
      local names = "ARM;ANGLE;HORIZON;BEEPER;PREARM;"
      local d = {}
      for i = 1, #names do d[#d + 1] = string.byte(names, i) end
      pushReply(cmd, d)
    elseif cmd == 119 then
      pushReply(cmd, { 0, 1, 2, 37, 38 })
    elseif cmd == 150 then
      local fl = FC.armed and 1 or 0
      local d = { 0, 0, 0, 0, 0, 0, fl, 0, 0, 0, 0, 0, 0, 4, 0 }
      d[#d + 1] = 0
      d[#d + 1] = 30
      local dd = FC.armDis or 0
      d[#d + 1] = dd % 256
      d[#d + 1] = math.floor(dd / 256) % 256
      d[#d + 1] = math.floor(dd / 65536) % 256
      d[#d + 1] = math.floor(dd / 16777216) % 256
      d[#d + 1] = 0
      d[#d + 1] = 30; d[#d + 1] = 0
      d[#d + 1] = 4
      d[#d + 1] = 2; d[#d + 1] = 0
      pushReply(cmd, d)
    elseif cmd == 35 then
      FC.modeSet = {}
      for i = 1, #p do FC.modeSet[i] = p[i] end
      local idx = p[1] + 1
      FC.modeRanges[idx] = { p[2], p[3], p[4], p[5] }
      pushReply(cmd, {})
    elseif cmd == 250 then
      FC.eeprom = FC.eeprom + 1
      pushReply(cmd, {})
    else
      pushReply(cmd, {})
    end
  end

  function crossfireTelemetryPush(cmd, payload)
    if cmd == nil then return true end
    local status = payload[3]
    local start = (status % 32) >= 16
    if start then
      rxCur = {}
      rxTotal = nil
      rxSawStart = true
    elseif not rxSawStart then
      return true
    end
    for i = 4, #payload do rxCur[#rxCur + 1] = payload[i] end
    if rxTotal == nil and #rxCur >= 2 then
      if rxCur[1] == 255 then
        if #rxCur >= 4 then rxTotal = 4 + rxCur[3] + rxCur[4] * 256 end
      else
        rxTotal = 2 + rxCur[1]
      end
    end
    if rxTotal and #rxCur >= rxTotal then
      rxSawStart = false
      local cmdId = rxCur[2]
      local p2 = {}
      for i = 3, rxTotal do p2[#p2 + 1] = rxCur[i] end
      handleRequest(cmdId, p2)
    end
    return true
  end

  function crossfireTelemetryPop()
    local f = toRadio[1]
    if not f then return nil end
    if f.at and nowTick < f.at then return nil end
    table.remove(toRadio, 1)
    return f.cmd, f.data
  end

  local f = assert(loadfile("BFTOOLS/bf_modes.lua"))
  local S = f()

  local fails = 0
  local function check(cond, name)
    if cond then print("PASS " .. name)
    else fails = fails + 1; print("FAIL " .. name .. "  screen=" .. screenText()) end
  end
  local function ticks(n)
    for i = 1, n do
      nowTick = nowTick + 1
      S.run(0)
    end
  end
  local function ev(e)
    nowTick = nowTick + 1
    S.run(e)
  end

  S.init()
  ticks(250)

  check(has("MODES 3/20"), "list header")
  check(has("01 ARM"), "mode name shown (1-byte last chunk)")
  check(has("AUX1 16-48"), "slot 1 shown")
  check(has("AUX2 32-48"), "slot 3 shown")

  -- armed block
  FC.armed = true
  ticks(150)
  ev(EVT_VIRTUAL_ENTER)
  ticks(20)
  check(has("BLOCKED"), "armed blocks edit")
  FC.armed = false
  ticks(150)

  -- edit slot 1 (ARM): ENTER -> mode select -> ENTER (ARM) -> capture -> confirm x2
  ev(EVT_VIRTUAL_ENTER)
  ticks(10)
  check(has("WIZ slot 1: mode"), "mode select view")
  check(has(">ARM"), "preselect ARM")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(has("Toggle the switch"), "capture view")
  CHVALS[7] = -1024; ticks(3)
  CHVALS[7] = 1024; ticks(3)
  CHVALS[7] = -1024; ticks(2)
  CHVALS[7] = 1024; ticks(3)
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(has("steps 24-48"), "capture computes steps 24-48 on AUX3")
  ev(EVT_VIRTUAL_ENTER)
  ticks(3)
  ev(EVT_VIRTUAL_ENTER)
  ticks(150)
  check(FC.modeSet ~= nil and FC.modeSet[1] == 0 and FC.modeSet[2] == 0
        and FC.modeSet[3] == 2 and FC.modeSet[4] == 24 and FC.modeSet[5] == 48,
        "MSP_SET_MODE_RANGE payload {0,0,2,24,48}")
  check(FC.eeprom == 1, "EEPROM written")
  check(has("AUX3 24-48"), "list re-read shows new slot")

  -- clear slot 2
  ev(EVT_VIRTUAL_NEXT)
  ticks(3)
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(has("WIZ slot 2: mode"), "mode select slot 2")
  for i = 1, 4 do ev(EVT_VIRTUAL_NEXT) end
  ticks(3)
  check(has(">(clear)"), "clear entry visible")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(has("clear slot (empty)"), "clear confirm view")
  ev(EVT_VIRTUAL_ENTER)
  ticks(3)
  ev(EVT_VIRTUAL_ENTER)
  ticks(150)
  check(FC.modeSet ~= nil and FC.modeSet[1] == 1 and FC.modeSet[2] == 0
        and FC.modeSet[3] == 0 and FC.modeSet[4] == 0 and FC.modeSet[5] == 0,
        "clear writes {1,0,0,0,0}")
  check(has("02 (empty)"), "slot 2 now shown empty")

  -- wizard abort via EXIT, then quit
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(has("WIZ slot 2: mode"), "wizard again")
  ev(EVT_VIRTUAL_EXIT)
  ticks(3)
  check(has("MODES"), "EXIT aborts wizard back to list")
  check(S.run(EVT_VIRTUAL_EXIT) == 1, "EXIT on list quits")

  -- arming disable flags display (NOPREARM = bit 10)
  FC.armDis = 1024
  ticks(150)
  check(has("dis:NOPREARM"), "displays arming-disable reason")
  FC.armDis = 0
  ticks(150)
  check(not has("dis:"), "no dis line when 0")

  -- transient lost BOXNAMES replies -> retry must recover the names
  FC.drop116 = 2
  S.init()
  ticks(900)
  check(has("01 ARM"), "names recovered after dropped BOXNAMES replies (retry)")
  check(not has("?"), "no '?' placeholder after retry")
  FC.drop116 = 0

  -- slow link: several chunks, total > old 1.5 s timeout, each gap < 2.5 s
  FC.gap116 = 110
  S.init()
  ticks(900)
  check(has("01 ARM"), "names read over slow multi-chunk reply (progress timeout)")
  FC.gap116 = nil

  check(#geo == 0, "no text out of bounds or overlapping")
  for i = 1, math.min(4, #geo) do print("  GEO: " .. geo[i]) end
  check(flagErr == 0, "expected font/colour flags per profile")
  return fails
end

local total = 0
for _, P in ipairs(PROFILES) do
  print("== PROFILE " .. P.name .. " ==")
  local f = runProfile(P)
  total = total + f
  print(f == 0 and "PROFILE OK" or ("PROFILE FAILS=" .. f))
end
print(total == 0 and "ALL OK" or ("FAILS=" .. total))
