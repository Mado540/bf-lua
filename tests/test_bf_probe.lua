-- test_bf_probe.lua — offline harness for bf_probe.lua (lupa / Lua 5.4)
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
  -- screen state + bbox checker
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

  -- time
  local nowTick = 0
  function getTime() return nowTick end
  function getVersion() return "2.10.4" end

  -- fake FC state
  local FC = {
    armed = false,
    motorCount = 4,
    setMotor = {},        -- last MSP_SET_MOTOR payload bytes
    dshot = {},           -- list of 0x3003 payload tables
    expects = {},
  }

  -- rx accumulation (radio -> FC)
  local rxCur, rxVer, rxTotal, rxSawStart = {}, 0, nil, false
  local toRadio = {}     -- queue {cmd=0x7B, data={...}}
  local replySeq = 0

  local function pushReply(ver, cmd, payload)
    local hdr = {}
    if ver == 1 then
      local size = #payload
      if size < 255 then
        hdr = { size, cmd }
      else
        hdr = { 255, cmd, size % 256, math.floor(size / 256) % 256 }
      end
    else
      hdr = { 0, cmd % 256, math.floor(cmd / 256) % 256, #payload % 256, math.floor(#payload / 256) % 256 }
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
      local status = (replySeq % 16) + ver * 32 + (first and 16 or 0)
      replySeq = replySeq + 1
      local frame = { 0xEA, 0xC8, status }
      for i = 1, #chunk do frame[#frame + 1] = chunk[i] end
      toRadio[#toRadio + 1] = { cmd = 0x7B, data = frame }
      pos = pos + CH
      first = false
    end
  end

  local function u16(v) return v % 256, math.floor(v / 256) % 256 end
  local function u32(v)
    return v % 256, math.floor(v / 256) % 256, math.floor(v / 65536) % 256, math.floor(v / 16777216) % 256
  end

  local function handleRequest(ver, cmd, p)
    if ver == 1 then
      if cmd == 1 then
        pushReply(1, cmd, { 0, 1, 48 })                       -- API 1.48
      elseif cmd == 2 then
        pushReply(1, cmd, { 66, 84, 70, 76 })                 -- BTFL
      elseif cmd == 3 then
        pushReply(1, cmd, { 26, 6, 1 })                       -- 26.6.1
      elseif cmd == 90 then
        pushReply(1, cmd, { 1, 1, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 })
      elseif cmd == 131 then
        local a, b = u16(2000); local c, d = u16(1000)
        pushReply(1, cmd, { 0, 0, a, b, c, d, 4, 14, 1, 0 })
      elseif cmd == 34 then
        local d = {}
        local slots = {
          { 0, 0, 16, 48 },   -- arm
          { 1, 1, 8, 24 },    -- angle
          { 37, 1, 32, 48 },  -- beeper
          { 0, 0, 0, 0 },
          { 0, 0, 0, 0 },
        }
        for s = 1, 20 do
          local sl = slots[s] or { 0, 0, 0, 0 }
          d[#d + 1] = sl[1]; d[#d + 1] = sl[2]; d[#d + 1] = sl[3]; d[#d + 1] = sl[4]
        end
        pushReply(1, cmd, d)                                  -- 80 bytes (chunked)
      elseif cmd == 36 then
        local a, b, c, e = u32(0x10440408)
        pushReply(1, cmd, { a, b, c, e })
      elseif cmd == 150 then
        local fl = FC.armed and 1 or 0
        local d = { 0, 0, 0, 0, 0, 0, fl, 0, 0, 0, 0, 0, 0, 4, 0 }
        d[#d + 1] = 0
        d[#d + 1] = 1
        d[#d + 1] = 0; d[#d + 1] = 0; d[#d + 1] = 0; d[#d + 1] = 0
        d[#d + 1] = 0
        d[#d + 1] = 30; d[#d + 1] = 0
        d[#d + 1] = 4
        d[#d + 1] = 2; d[#d + 1] = 0
        pushReply(1, cmd, d)
      elseif cmd == 139 then
        local d = { 4 }
        for i = 1, 4 do
          local a, b, c, e = u32(1000 * i)
          d[#d + 1] = a; d[#d + 1] = b; d[#d + 1] = c; d[#d + 1] = e
          d[#d + 1] = 0; d[#d + 1] = 0
          d[#d + 1] = 35
          d[#d + 1] = 0; d[#d + 1] = 0
          d[#d + 1] = 0; d[#d + 1] = 0
          d[#d + 1] = 0; d[#d + 1] = 0
        end
        pushReply(1, cmd, d)
      elseif cmd == 42 then
        pushReply(1, cmd, { 3, 0 })      -- QUADX, yaw not reversed
      elseif cmd == 250 then
        FC.eeprom = (FC.eeprom or 0) + 1
        pushReply(1, cmd, {})
      elseif cmd == 214 then
        FC.setMotor = {}
        for i = 1, #p do FC.setMotor[i] = p[i] end
        pushReply(1, cmd, {})
      else
        pushReply(1, cmd, {})
      end
    else
      if cmd == 0x3011 then
        local s = "E=craft_name T=STRING V=Fury H=0"
        local d = {}
        for i = 1, #s do d[#d + 1] = string.byte(s, i) end
        pushReply(2, cmd, d)
      elseif cmd == 0x3001 then
        pushReply(2, cmd, { 8, 0, 1, 2, 3, 4, 5, 6, 7 })
      elseif cmd == 0x3002 then
        FC.reorder = {}
        for i = 1, #p do FC.reorder[i] = p[i] end
        pushReply(2, cmd, {})
      elseif cmd == 0x3003 then
        FC.dshot[#FC.dshot + 1] = p
        pushReply(2, cmd, {})
      else
        pushReply(2, cmd, {})
      end
    end
  end

  function crossfireTelemetryPush(cmd, payload)
    if cmd == nil then return true end
    local status = payload[3]
    local ver = math.floor(status / 32) % 4
    local start = (status % 32) >= 16
    if start then
      rxCur = {}
      rxVer = ver
      rxTotal = nil
      rxSawStart = true
    elseif not rxSawStart then
      return true
    end
    for i = 4, #payload do rxCur[#rxCur + 1] = payload[i] end
    if rxTotal == nil then
      if rxVer == 1 then
        if #rxCur >= 2 then
          if rxCur[1] == 255 then
            if #rxCur >= 4 then rxTotal = 4 + rxCur[3] + rxCur[4] * 256 end
          else
            rxTotal = 2 + rxCur[1]
          end
        end
      else
        if #rxCur >= 5 then
          rxTotal = 5 + rxCur[4] + rxCur[5] * 256
        end
      end
    end
    if rxTotal and #rxCur >= rxTotal then
      rxSawStart = false
      local cmdId, payload2
      if rxVer == 1 then
        cmdId = rxCur[2]
        payload2 = {}
        for i = 3, rxTotal do payload2[#payload2 + 1] = rxCur[i] end
      else
        cmdId = rxCur[2] + rxCur[3] * 256
        payload2 = {}
        for i = 6, rxTotal do payload2[#payload2 + 1] = rxCur[i] end
      end
      handleRequest(rxVer, cmdId, payload2)
    end
    return true
  end

  function crossfireTelemetryPop()
    local f = table.remove(toRadio, 1)
    if not f then return nil end
    return f.cmd, f.data
  end

  -- load script fresh for this profile
  local f = assert(loadfile("BFTOOLS/bf_probe.lua"))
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
  ticks(400)

  check(has("API 1.48 BTFL 26.6.1"), "probe api/variant/version")
  check(has("Mot 4 D300 bd:1"), "probe motor config")
  check(has("Mod 3/20"), "probe mode ranges chunked")
  check(has("TELE:on"), "probe telemetry feature")
  check(has("done"), "probe done")

  -- motor page
  ev(EVT_VIRTUAL_NEXT_PAGE)
  ticks(150)
  check(has("MOTOR"), "motor page shown")
  check(has("armed:no"), "status poll shows disarmed")

  check(#FC.setMotor > 0, "set_motor called in init")

  ev(EVT_VIRTUAL_NEXT)
  ev(EVT_VIRTUAL_NEXT)
  ticks(5)
  FC.setMotor = {}
  ev(EVT_VIRTUAL_ENTER)
  ticks(50)
  check(FC.setMotor[1] == 0x4C and FC.setMotor[2] == 0x04, "spin sends motor1=1100")
  check(FC.setMotor[3] == 0xE8 and FC.setMotor[4] == 0x03, "spin other motors=1000")

  FC.setMotor = {}
  ticks(320)
  check(FC.setMotor[1] == 0xE8 and FC.setMotor[2] == 0x03 and FC.setMotor[3] == 0xE8, "spin timeout zeroes motors")

  FC.armed = true
  ticks(150)
  FC.setMotor = {}
  ev(EVT_VIRTUAL_ENTER)
  ticks(50)
  check(has("BLOCKED") or #FC.setMotor == 0, "armed blocks spin")
  check(#FC.setMotor == 0, "no set_motor while armed")
  FC.armed = false
  ticks(150)

  ev(EVT_VIRTUAL_NEXT)
  ticks(3)
  FC.dshot = {}
  ev(EVT_VIRTUAL_ENTER)
  ticks(30)
  check(#FC.dshot == 1 and FC.dshot[1][3] == 1 and FC.dshot[1][4] == 1, "beep sends dshot beacon")

  ev(EVT_VIRTUAL_NEXT)
  ticks(3)
  FC.dshot = {}
  ev(EVT_VIRTUAL_ENTER)
  ticks(3)
  check(#FC.dshot == 0, "dir requires confirm")
  ev(EVT_VIRTUAL_ENTER)
  ticks(30)
  check(#FC.dshot == 1, "dir executed after confirm")
  check(#FC.dshot == 1 and FC.dshot[1][3] == 2 and FC.dshot[1][4] == 8 and FC.dshot[1][5] == 12, "dir REV payload cmds 8,12")

  FC.setMotor = {}
  ev(EVT_VIRTUAL_EXIT)
  ticks(5)
  check(FC.setMotor[1] == 0xE8, "exit motor page zeroes")
  check(has("API"), "back to probe page")

  -- page 3: MAP
  ev(EVT_VIRTUAL_PREV_PAGE)
  ticks(150)
  check(has("MAP QUADX"), "map page shows mixer")
  check(has("map 1 2 3 4"), "map shows current reordering")

  local function dialN(n)
    for i = 1, n do ev(EVT_VIRTUAL_NEXT) end
  end
  FC.setMotor = {}
  ev(EVT_VIRTUAL_ENTER)
  ticks(10)
  check(FC.setMotor[1] == 0x38 and FC.setMotor[2] == 0x04, "wizard spins M1 @1080")
  dialN(3); ev(EVT_VIRTUAL_ENTER)
  ticks(10)
  check(has("WIZ 2/4"), "wizard step 2")
  dialN(3); ev(EVT_VIRTUAL_ENTER)
  ticks(10)
  dialN(3); ev(EVT_VIRTUAL_ENTER)
  ticks(10)
  dialN(3); ev(EVT_VIRTUAL_ENTER)
  ticks(10)
  check(has("new 1 3 2 4"), "wizard computed new map 1 3 2 4")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  ev(EVT_VIRTUAL_ENTER)
  ticks(40)
  check(FC.reorder ~= nil and FC.reorder[1] == 4 and FC.reorder[2] == 0
        and FC.reorder[3] == 2 and FC.reorder[4] == 1 and FC.reorder[5] == 3,
        "0x3002 written with {4,0,2,1,3}")
  check(FC.eeprom ~= nil and FC.eeprom >= 1, "EEPROM write sent")
  check(has("map 1 3 2 4"), "map updated after save")

  FC.setMotor = {}
  ev(EVT_VIRTUAL_EXIT)
  ticks(5)
  check(FC.setMotor[1] == 0xE8, "exit map page zeroes")
  check(has("API"), "back to probe page 2")

  check(S.run(EVT_VIRTUAL_EXIT) == 1, "exit on probe page returns 1")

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
