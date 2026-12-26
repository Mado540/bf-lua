-- test_bf_blackbox.lua — offline harness for bf_blackbox.lua (lupa / Lua 5.4)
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

  local nowTick = 0
  function getTime() return nowTick end
  function getVersion() return "2.10.4" end

  local FC = {
    armed = false,
    bbSup = 1,
    bbDev = 1,
    bbDenom = 4,
    bbSample = 2,               -- 1/4
    flFlags = 3,
    total = 16 * 1024 * 1024,
    used = 4 * 1024 * 1024,
    eraseCount = 0,
    rebootMode = nil,
  }
  local toRadio = {}
  local rxCur, rxTotal, rxSawStart = {}, nil, false
  local replySeq = 0

  local function pushReply(cmd, payload)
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
    while pos <= #body do
      local chunk = {}
      for i = pos, math.min(pos + CH - 1, #body) do chunk[#chunk + 1] = body[i] end
      local status = (replySeq % 16) + 32 + (first and 16 or 0)
      replySeq = replySeq + 1
      local frame = { 0xEA, 0xC8, status }
      for i = 1, #chunk do frame[#frame + 1] = chunk[i] end
      toRadio[#toRadio + 1] = { cmd = 0x7B, data = frame }
      pos = pos + CH
      first = false
    end
  end

  local function u32bytes(v)
    return v % 256, math.floor(v / 256) % 256,
           math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256
  end

  local function handleRequest(cmd, p)
    if cmd == 150 then
      local fl = FC.armed and 1 or 0
      local d = { 0, 0, 0, 0, 0, 0, fl, 0, 0, 0, 0, 0, 0, 4, 0 }
      d[#d + 1] = 0
      d[#d + 1] = 30
      d[#d + 1] = 0; d[#d + 1] = 0; d[#d + 1] = 0; d[#d + 1] = 0
      d[#d + 1] = 0
      d[#d + 1] = 30; d[#d + 1] = 0
      d[#d + 1] = 4
      d[#d + 1] = 2; d[#d + 1] = 0
      pushReply(cmd, d)
    elseif cmd == 80 then
      pushReply(cmd, {
        FC.bbSup, FC.bbDev, 1, FC.bbDenom, 0, 0, FC.bbSample,
        0, 0, 0, 0,
      })
    elseif cmd == 70 then
      local a, b, c, e = u32bytes(FC.total)
      local f, g, h, i = u32bytes(FC.used)
      pushReply(cmd, { FC.flFlags, 0, 0, 0, 0, a, b, c, e, f, g, h, i })
    elseif cmd == 72 then
      FC.eraseCount = FC.eraseCount + 1
      FC.used = 0
      pushReply(cmd, {})
    elseif cmd == 68 then
      FC.rebootMode = p[1] or 0
      pushReply(cmd, { FC.rebootMode })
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
    local f = table.remove(toRadio, 1)
    if not f then return nil end
    return f.cmd, f.data
  end

  local f = assert(loadfile("wtshtf/bf_blackbox.lua"))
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
  ticks(150)

  check(has("BLACKBOX"), "header shown")
  check(has("armed:no"), "armed status read")
  check(has("Dev: FLASH  Rate: 1/4"), "blackbox device and rate")
  check(has("Flash: 16.0 MB"), "flash total size")
  check(has("Used: 25% (4.0 MB)"), "flash used size/percent")
  check(has("Free: 12.0 MB"), "flash free size")
  check(has("State: READY"), "state ready")
  check(has("ENT=refresh"), "refresh hint")

  -- full flash
  FC.used = FC.total
  ev(EVT_VIRTUAL_ENTER)
  ticks(120)
  check(has("Used: 100% (16.0 MB)"), "full 100% shown")
  check(has("State: FULL - erase!"), "full warning shown")

  -- armed block on erase page
  FC.armed = true
  ticks(150)
  ev(EVT_VIRTUAL_NEXT_PAGE)
  ticks(10)
  check(has("ERASE FLASH?"), "erase page shown")
  check(has("ARMED - can't erase"), "erase page warns armed")
  ev(EVT_VIRTUAL_ENTER)
  ticks(10)
  check(FC.eraseCount == 0, "no erase while armed")
  check(has("BLOCKED: ARMED!"), "erase blocked message")

  -- disarm, double ENTER erases
  FC.armed = false
  ticks(150)
  ev(EVT_VIRTUAL_ENTER)
  ticks(8)
  check(FC.eraseCount == 0, "first ENTER only arms confirmation")
  check(has("press ENTER again"), "first ENTER asks to confirm")
  ev(EVT_VIRTUAL_ENTER)
  ticks(40)
  check(FC.eraseCount == 1, "second ENTER sends dataflash erase")
  ticks(120)
  ev(EVT_VIRTUAL_EXIT)
  ticks(150)
  check(has("Used: 0% (0 B)"), "used cleared after erase")
  check(has("State: READY"), "state ready after erase")

  -- no flash board
  FC.flFlags = 0
  FC.total = 0
  FC.used = 0
  ev(EVT_VIRTUAL_ENTER)
  ticks(120)
  check(has("Flash: none"), "no flash board reported")
  check(has("State: NO FLASH"), "no flash state")

  -- USB MSC reboot page (phone OTG copy)
  FC.flFlags = 3
  FC.total = 16 * 1024 * 1024
  FC.used = 0
  ev(EVT_VIRTUAL_ENTER)
  ticks(120)
  ev(EVT_VIRTUAL_NEXT_PAGE)
  ev(EVT_VIRTUAL_NEXT_PAGE)
  ticks(10)
  check(has("USB MSC MODE"), "MSC page shown")
  check(has("phone (OTG host)"), "MSC page mentions phone OTG")
  ev(EVT_VIRTUAL_ENTER)
  ticks(8)
  check(FC.rebootMode == nil, "first ENTER only arms MSC confirm")
  check(has("press ENTER again"), "MSC first ENTER asks to confirm")
  ev(EVT_VIRTUAL_ENTER)
  ticks(30)
  check(FC.rebootMode == 2, "second ENTER sends MSP_REBOOT MSC (2)")
  check(has("Rebooting to MSC..."), "MSC reboot status shown")
  check(has("Then power-cycle FC"), "MSC power-cycle hint shown")
  ev(EVT_VIRTUAL_EXIT)
  ticks(10)
  check(has("BLACKBOX"), "EXIT on MSC page returns to status")

  -- exit on page 1 quits
  check(S.run(EVT_VIRTUAL_EXIT) == 1, "EXIT on page 1 quits")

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
