-- test_bf_idle.lua — offline harness for bf_idle.lua (lupa / Lua 5.4)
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

  -- fake FatFs io
  local files = {}
  io = {
    open = function(path, mode)
      if mode == "r" then
        if files[path] == nil then return nil end
        return { data = files[path], pos = 1 }
      else
        files[path] = ""
        return { path = path }
      end
    end,
    read = function(f, n)
      local d = f.data or ""
      local out = string.sub(d, f.pos or 1, (f.pos or 1) + n - 1)
      f.pos = (f.pos or 1) + n
      return out
    end,
    write = function(f, s)
      files[f.path] = string.gsub(tostring(s), "^%s+", "")
      return f
    end,
    close = function(f) return true end,
  }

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
    motorIdle = 550,
    eeprom = 0,
    rebootMode = nil,
    motors = { 1000, 1000, 1000, 1000 },
    minStart = { 1056, 1056, 1056, 1059 },
    dshotTele = 1,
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
    elseif cmd == 90 then
      local lo = FC.motorIdle % 256
      local hi = math.floor(FC.motorIdle / 256) % 256
      pushReply(cmd, {
        1, 1, 0, 6, 0, 0,
        lo, hi,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      })
    elseif cmd == 91 then
      FC.motorIdle = (p[7] or 0) + (p[8] or 0) * 256
      pushReply(cmd, {})
    elseif cmd == 131 then
      pushReply(cmd, { 0, 0, 232, 3, 232, 3, 4, 14, FC.dshotTele, 0, 0, 0 })
    elseif cmd == 139 then
      local d = { 4 }
      for i = 1, 4 do
        local thr = FC.motors[i] or 1000
        local r = 0
        if thr >= FC.minStart[i] then
          r = 600 + (thr - 1000) * 100
        end
        local a, b, c, e = u32bytes(r)
        d[#d + 1] = a; d[#d + 1] = b; d[#d + 1] = c; d[#d + 1] = e
        d[#d + 1] = 0; d[#d + 1] = 0
        d[#d + 1] = 35
        d[#d + 1] = 0; d[#d + 1] = 0
        d[#d + 1] = 0; d[#d + 1] = 0
        d[#d + 1] = 0; d[#d + 1] = 0
      end
      pushReply(cmd, d)
    elseif cmd == 214 then
      local n = #p // 2
      for i = 1, n do
        FC.motors[i] = (p[(i - 1) * 2 + 1] or 0) + (p[(i - 1) * 2 + 2] or 0) * 256
      end
      pushReply(cmd, {})
    elseif cmd == 250 then
      FC.eeprom = FC.eeprom + 1
      pushReply(cmd, {})
    elseif cmd == 68 then
      FC.rebootMode = p[1] or 0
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
    local f = table.remove(toRadio, 1)
    if not f then return nil end
    return f.cmd, f.data
  end

  local f = assert(loadfile("wtshtf/bf_idle.lua"))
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

  -- 1) armed block
  FC.armed = true
  S.init()
  ticks(200)
  check(has("MOTOR IDLE"), "status page shown")
  check(has("armed:ARMED!"), "armed status read")
  ev(EVT_VIRTUAL_NEXT_PAGE)
  ticks(10)
  check(has("SCAN IDLE  PROPS OFF!"), "scan page shown")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  ev(EVT_VIRTUAL_ENTER)
  ticks(20)
  check(has("BLOCKED: ARMED!"), "armed blocks scan")
  check(FC.motors[1] == 1000, "no motor spin while armed")
  ev(EVT_VIRTUAL_EXIT)
  ticks(10)

  -- 2) normal scan -> save -> restore
  FC.armed = false
  FC.motorIdle = 550
  FC.eeprom = 0
  FC.rebootMode = nil
  FC.motors = { 1000, 1000, 1000, 1000 }
  files = {}
  S.init()
  ticks(200)
  check(has("Current: 550 (5.5%)"), "current idle read")
  check(has("Backup: none"), "no backup initially")
  check(has("DShot telem: on"), "dshot telemetry detected")

  ev(EVT_VIRTUAL_NEXT_PAGE)
  ticks(10)
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(has("PROPS OFF? ENTER again"), "scan asks confirm")
  check(FC.motors[1] == 1000, "no spin before confirm")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(FC.motors[1] == 1056, "scan starts at current idle throttle")
  ticks(700)
  check(has("Stopped: found 580"), "auto-stop at idle 580")
  check(FC.motors[1] == 1000 and FC.motors[4] == 1000, "motors zeroed after auto-stop")

  ev(EVT_VIRTUAL_NEXT_PAGE)
  ticks(10)
  check(has("SAVE NEW IDLE"), "save page shown")
  check(has("New: 580 (5.8%)"), "save page new value")
  check(has("Delta: +30 (+0.3%)"), "save page delta")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(FC.motorIdle == 550, "save needs double ENTER")
  check(has("press ENTER again"), "save confirm message")
  ev(EVT_VIRTUAL_ENTER)
  ticks(80)
  check(FC.motorIdle == 580, "save writes motor_idle 580")
  check(FC.eeprom == 1, "save writes EEPROM")
  check(FC.rebootMode == 0, "save reboots FC")
  check(has("Saved 580"), "saved message shown")
  check(files["/SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt"] == "550", "backup file has old value")

  -- new tool session sees backup and offers restore
  FC.rebootMode = nil
  FC.motors = { 1000, 1000, 1000, 1000 }
  S.init()
  ticks(200)
  check(has("Current: 580 (5.8%)"), "new session reads current 580")
  check(has("Backup: 550 (5.5%)"), "new session reads backup 550")
  ev(EVT_VIRTUAL_PREV_PAGE)
  ticks(10)
  check(has("RESTORE IDLE"), "restore page shown")
  check(has("Backup: 550 (5.5%)"), "restore page backup value")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  ev(EVT_VIRTUAL_ENTER)
  ticks(80)
  check(FC.motorIdle == 550, "restore writes motor_idle 550")
  check(FC.eeprom == 2, "restore writes EEPROM")
  check(FC.rebootMode == 0, "restore reboots FC")

  -- old backup path (pre-WTSHTF layout) still read as fallback
  files["/SCRIPTS/TOOLS/WTSHTF/bf_idle_backup.txt"] = nil
  files["/SCRIPTS/TOOLS/bf_idle_backup.txt"] = "600"
  FC.motorIdle = 580
  FC.rebootMode = nil
  S.init()
  ticks(200)
  check(has("Backup: 600 (6.0%)"), "old top-level backup path read as fallback")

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
