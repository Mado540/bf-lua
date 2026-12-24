-- test_bf_probe.lua — offline harness for bf_probe.lua (lupa / Lua 5.4)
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
EVT_VIRTUAL_NEXT_REPT = 109
EVT_VIRTUAL_PREV_REPT = 110
EVT_VIRTUAL_INC_REPT = 111
EVT_VIRTUAL_DEC_REPT = 112

SMLSIZE = 0

-- screen
local screen = {}
lcd = {
  clear = function() screen = {} end,
  drawText = function(x, y, s, f) screen[#screen + 1] = { y = y, s = tostring(s) } end,
}
CHVALS = {}
function getValue(name)
  local n = tonumber(string.match(tostring(name), "^ch(%d+)$"))
  if not n then return 0 end
  return CHVALS[n] or 0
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
  modeRanges = { { 0, 0, 16, 48 }, { 1, 1, 8, 24 }, { 37, 1, 32, 48 } },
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
  -- p = payload bytes (1-based)
  if ver == 1 then
    if cmd == 1 then
      pushReply(1, cmd, { 0, 1, 48 })                       -- API 1.48
    elseif cmd == 2 then
      pushReply(1, cmd, { 66, 84, 70, 76 })                 -- BTFL
    elseif cmd == 3 then
      pushReply(1, cmd, { 26, 6, 1 })                       -- 26.6.1
    elseif cmd == 90 then
      -- gyro_sync, pid_proc, cont, motorProtocol(6=D300)...
      pushReply(1, cmd, { 1, 1, 0, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 })
    elseif cmd == 131 then
      local a, b = u16(2000); local c, d = u16(1000)
      pushReply(1, cmd, { 0, 0, a, b, c, d, 4, 14, 1, 0 })
    elseif cmd == 34 then
      local d = {}
      for s = 1, 20 do
        local sl = FC.modeRanges[s] or { 0, 0, 0, 0 }
        d[#d + 1] = sl[1]; d[#d + 1] = sl[2]; d[#d + 1] = sl[3]; d[#d + 1] = sl[4]
      end
      pushReply(1, cmd, d)                                  -- 80 bytes (chunked)
    elseif cmd == 36 then
      local a, b, c, e = u32(0x10440408)
      pushReply(1, cmd, { a, b, c, e })
    elseif cmd == 150 then
      -- STATUS_EX: 15 bytes prefix then extras
      local fl = FC.armed and 1 or 0
      local d = { 0, 0, 0, 0, 0, 0, fl, 0, 0, 0, 0, 0, 0, 4, 0 }
      d[#d + 1] = 0          -- byteCount
      d[#d + 1] = 1          -- arming disable count
      d[#d + 1] = 0; d[#d + 1] = 0; d[#d + 1] = 0; d[#d + 1] = 0
      d[#d + 1] = 0          -- config state
      d[#d + 1] = 30; d[#d + 1] = 0
      d[#d + 1] = 4
      d[#d + 1] = 2; d[#d + 1] = 0
      pushReply(1, cmd, d)
    elseif cmd == 139 then
      local d = { 4 }
      for i = 1, 4 do
        local a, b, c, e = u32(1000 * i)
        d[#d + 1] = a; d[#d + 1] = b; d[#d + 1] = c; d[#d + 1] = e
        d[#d + 1] = 0; d[#d + 1] = 0       -- invalid
        d[#d + 1] = 35                      -- temp
        d[#d + 1] = 0; d[#d + 1] = 0
        d[#d + 1] = 0; d[#d + 1] = 0
        d[#d + 1] = 0; d[#d + 1] = 0
      end
      pushReply(1, cmd, d)
    elseif cmd == 116 then
      local names = "ARM;ANGLE;HORIZON;BEEPER;PREARM;"
      local d = {}
      for i = 1, #names do d[#d + 1] = string.byte(names, i) end
      pushReply(1, cmd, d)
    elseif cmd == 119 then
      pushReply(1, cmd, { 0, 1, 2, 37, 38 })
    elseif cmd == 35 then
      FC.modeSet = {}
      for i = 1, #p do FC.modeSet[i] = p[i] end
      local idx = p[1] + 1
      FC.modeRanges[idx] = { p[2], p[3], p[4], p[5] }
      pushReply(1, cmd, {})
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

-- load script
local f = assert(loadfile("bf_probe.lua"))
local S = f()

-- helpers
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

-- zero on init happened
check(#FC.setMotor > 0, "set_motor called in init")

-- focus navigation: 1 -> 2 -> 3
ev(EVT_VIRTUAL_NEXT)
ev(EVT_VIRTUAL_NEXT)
ticks(5)
-- press ENTER on SPIN (focus 3)
FC.setMotor = {}
ev(EVT_VIRTUAL_ENTER)
ticks(50)
-- payload: motor1 = 1100 -> 0x44C -> 0x4C,0x04 ; others 1000 -> 0xE8,0x03
check(FC.setMotor[1] == 0x4C and FC.setMotor[2] == 0x04, "spin sends motor1=1100")
check(FC.setMotor[3] == 0xE8 and FC.setMotor[4] == 0x03, "spin other motors=1000")

-- past spin window -> zero
FC.setMotor = {}
ticks(320)
check(FC.setMotor[1] == 0xE8 and FC.setMotor[2] == 0x03 and FC.setMotor[3] == 0xE8, "spin timeout zeroes motors")

-- armed block
FC.armed = true
ticks(150)   -- let status poll come
FC.setMotor = {}
ev(EVT_VIRTUAL_ENTER)  -- SPIN again (focus still 3)
ticks(50)
check(has("BLOCKED") or #FC.setMotor == 0, "armed blocks spin")
check(#FC.setMotor == 0, "no set_motor while armed")
FC.armed = false
ticks(150)

-- focus 4 (Beep) from 3: NEXT once
ev(EVT_VIRTUAL_NEXT)
ticks(3)
FC.dshot = {}
ev(EVT_VIRTUAL_ENTER)
ticks(30)
check(#FC.dshot == 1 and FC.dshot[1][3] == 1 and FC.dshot[1][4] == 1, "beep sends dshot beacon")

-- focus 5 (Dir REV): NEXT once; needs double ENTER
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

-- exit motor page -> zero
FC.setMotor = {}
ev(EVT_VIRTUAL_EXIT)
ticks(5)
check(FC.setMotor[1] == 0xE8, "exit motor page zeroes")
check(has("API"), "back to probe page")

-- page 3: MAP
ev(EVT_VIRTUAL_NEXT_PAGE)     -- page 1 -> 2
ev(EVT_VIRTUAL_NEXT_PAGE)     -- page 2 -> 3
ticks(150)
check(has("MAP QUADX"), "map page shows mixer")
check(has("map 1 2 3 4"), "map shows current reordering")

-- wizard: simulate swap 2<->3 (obs: M1 RR, M2 RL, M3 FR, M4 FL)
local function dialN(n)
  for i = 1, n do ev(EVT_VIRTUAL_NEXT) end
end
FC.setMotor = {}
ev(EVT_VIRTUAL_ENTER)         -- start wizard -> spins M1
ticks(10)
check(FC.setMotor[1] == 0x38 and FC.setMotor[2] == 0x04, "wizard spins M1 @1080")
dialN(3); ev(EVT_VIRTUAL_ENTER)   -- M1 at RR (sel 1->4)
ticks(10)
check(has("WIZ 2/4"), "wizard step 2")
dialN(3); ev(EVT_VIRTUAL_ENTER)   -- M2 at RL (sel 4->3)
ticks(10)
dialN(3); ev(EVT_VIRTUAL_ENTER)   -- M3 at FR (sel 3->2)
ticks(10)
dialN(3); ev(EVT_VIRTUAL_ENTER)   -- M4 at FL (sel 2->1)
ticks(10)
check(has("new 1 3 2 4"), "wizard computed new map 1 3 2 4")
ev(EVT_VIRTUAL_ENTER)
ticks(5)
ev(EVT_VIRTUAL_ENTER)             -- confirm
ticks(40)
check(FC.reorder ~= nil and FC.reorder[1] == 4 and FC.reorder[2] == 0
      and FC.reorder[3] == 2 and FC.reorder[4] == 1 and FC.reorder[5] == 3,
      "0x3002 written with {4,0,2,1,3}")
check(FC.eeprom ~= nil and FC.eeprom >= 1, "EEPROM write sent")
check(has("map 1 3 2 4"), "map updated after save")

-- exit map page -> back to page 1 (zero)
FC.setMotor = {}
ev(EVT_VIRTUAL_EXIT)
ticks(5)
check(FC.setMotor[1] == 0xE8, "exit map page zeroes")
check(has("API"), "back to probe page 2")

-- page 4: MODES
ev(EVT_VIRTUAL_PREV_PAGE)   -- from page 1 -> page 4
ticks(250)
check(has("MODES 3/20"), "modes page shows count")
check(has("AUX1 16-48"), "modes list shows slot 1")

ev(EVT_VIRTUAL_NEXT)        -- msel 1 -> 2
ev(EVT_VIRTUAL_NEXT)        -- 2 -> 3
ticks(3)
ev(EVT_VIRTUAL_ENTER)       -- mode select
ticks(3)
check(has("WIZ slot 3: mode"), "mode select view")
check(has(">BEEPER"), "preselect current mode BEEPER")
ev(EVT_VIRTUAL_ENTER)       -- -> capture
ticks(3)
check(has("Toggle the switch"), "capture view")
CHVALS[7] = -1024; ticks(3)
CHVALS[7] = 1024; ticks(3)
CHVALS[7] = -1024; ticks(2)
CHVALS[7] = 1024; ticks(3)
ev(EVT_VIRTUAL_ENTER)       -- capture with switch ON (high)
ticks(5)
check(has("steps 24-48"), "capture computes steps 24-48 on AUX3")
ev(EVT_VIRTUAL_ENTER)       -- confirm 1/2
ticks(3)
ev(EVT_VIRTUAL_ENTER)       -- save
ticks(120)
check(FC.modeSet ~= nil and FC.modeSet[1] == 2 and FC.modeSet[2] == 37
      and FC.modeSet[3] == 2 and FC.modeSet[4] == 24 and FC.modeSet[5] == 48,
      "MSP_SET_MODE_RANGE payload {2,37,2,24,48}")
check(FC.eeprom ~= nil and FC.eeprom >= 2, "EEPROM written after mode set")
check(has("AUX3 24-48"), "modes list re-read shows AUX3 24-48")

FC.setMotor = {}
ev(EVT_VIRTUAL_EXIT)
ticks(5)
check(has("API"), "back to probe page from modes")

-- exit on probe page -> quit
check(S.run(EVT_VIRTUAL_EXIT) == 1, "exit on probe page returns 1")

print(fails == 0 and "ALL OK" or ("FAILS=" .. fails))
