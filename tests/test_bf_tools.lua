-- test_bf_tools.lua — offline harness for bf_tools.lua launcher (lupa / Lua 5.4)
-- Runs the scenario on three screen profiles and checks text bboxes.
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
  function crossfireTelemetryPush() return true end
  function crossfireTelemetryPop() return nil end

  local loadCalls = {}
  local failNext = false
  local function realLoadScript(path)
    loadCalls[#loadCalls + 1] = path
    if failNext then
      failNext = false
      return nil, "missing"
    end
    local map = {
      ["/SCRIPTS/TOOLS/BFTOOLS/bf_probe.lua"] = "BFTOOLS/bf_probe.lua",
      ["/SCRIPTS/TOOLS/BFTOOLS/bf_modes.lua"] = "BFTOOLS/bf_modes.lua",
      ["/SCRIPTS/TOOLS/WTSHTF/bf_idle.lua"] = "wtshtf/bf_idle.lua",
      ["/SCRIPTS/TOOLS/WTSHTF/bf_blackbox.lua"] = "wtshtf/bf_blackbox.lua",
    }
    local rel = map[path]
    if not rel then return nil, "not found" end
    local f, err = loadfile(rel)
    if not f then return nil, err end
    return f
  end
  loadScript = realLoadScript

  local f = assert(loadfile("bf_tools.lua"))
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
  ticks(5)
  check(has("BF-Tools"), "root menu title shown")
  check(has("> Probe"), "Probe selected by default")
  check(has("Modes"), "Modes listed")
  check(has("WTSHTF"), "WTSHTF group listed last")
  check(has("Info, motors, map"), "selected tool description shown")
  check(has("Dial=select ENT=run"), "menu hint shown")

  ev(EVT_VIRTUAL_NEXT)
  ticks(2)
  check(has("> Modes"), "dial moves selection to Modes")
  check(has("Mode ranges editor"), "description follows selection")
  ev(EVT_VIRTUAL_NEXT)
  ticks(2)
  check(has("> WTSHTF"), "dial moves selection to WTSHTF group")
  check(has("Emergency tools"), "group description shown")
  check(has("Dial=select ENT=open"), "group hint shown")

  -- open WTSHTF submenu
  ev(EVT_VIRTUAL_ENTER)
  ticks(2)
  check(has("> Motor idle"), "submenu first entry selected")
  check(has("Blackbox"), "submenu second entry listed")
  check(has("Scan minimal motor idle"), "submenu description shown")
  check(has("Dial=select ENT=run"), "submenu hint shown")
  ev(EVT_VIRTUAL_NEXT)
  ticks(2)
  check(has("> Blackbox"), "dial moves selection to Blackbox")
  check(has("Blackbox logs & USB MSC"), "description follows selection in submenu")
  ev(EVT_VIRTUAL_PREV)
  ticks(2)
  check(has("> Motor idle"), "dial back to Motor idle")

  -- launch Motor idle (loads wtshtf/bf_idle.lua and forwards events)
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(loadCalls[#loadCalls] == "/SCRIPTS/TOOLS/WTSHTF/bf_idle.lua", "launcher loads bf_idle from WTSHTF folder")
  check(has("MOTOR IDLE"), "child bf_idle draws its status page")
  check(not has("BF-Tools"), "launcher does not draw over child")

  -- EXIT inside child returns to WTSHTF submenu, not out of Tools
  local res = S.run(EVT_VIRTUAL_EXIT)
  ticks(2)
  check(res == 0, "child EXIT does not quit the launcher")
  check(has("> Motor idle") and not has("> Probe"), "back on WTSHTF submenu after child exit")
  check(has("back: Motor idle"), "menu reports returned tool")

  -- launch Blackbox
  ev(EVT_VIRTUAL_NEXT)
  ticks(2)
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(loadCalls[#loadCalls] == "/SCRIPTS/TOOLS/WTSHTF/bf_blackbox.lua", "launcher loads bf_blackbox from WTSHTF folder")
  check(has("BLACKBOX"), "child bf_blackbox draws its status page")
  S.run(EVT_VIRTUAL_EXIT)
  ticks(2)
  check(has("> Blackbox") and has("back: Blackbox"), "EXIT from blackbox returns to submenu")

  -- load failure is reported and stays on submenu
  failNext = true
  ev(EVT_VIRTUAL_ENTER)
  ticks(2)
  check(has("load failed: Blackbox"), "missing child script reports load failure")
  check(has("> Blackbox"), "submenu stays after load failure")

  -- EXIT in submenu returns to root (selection on WTSHTF kept)
  local r2 = S.run(EVT_VIRTUAL_EXIT)
  ticks(2)
  check(r2 == 0, "EXIT in submenu does not quit the launcher")
  check(has("BF-Tools") and has("> WTSHTF"), "submenu EXIT returns to root on WTSHTF row")

  -- launch Probe from root
  ev(EVT_VIRTUAL_PREV)
  ev(EVT_VIRTUAL_PREV)
  ticks(2)
  check(has("> Probe"), "dial back to Probe")
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(loadCalls[#loadCalls] == "/SCRIPTS/TOOLS/BFTOOLS/bf_probe.lua", "launcher loads bf_probe from BFTOOLS folder")
  check(has("PAGE> next"), "child bf_probe draws its probe page")
  S.run(EVT_VIRTUAL_EXIT)
  ticks(2)
  check(has("BF-Tools") and has("back: Probe"), "EXIT from probe returns to root")

  -- launch Modes from root
  ev(EVT_VIRTUAL_NEXT)
  ticks(2)
  ev(EVT_VIRTUAL_ENTER)
  ticks(5)
  check(loadCalls[#loadCalls] == "/SCRIPTS/TOOLS/BFTOOLS/bf_modes.lua", "launcher loads bf_modes from BFTOOLS folder")
  check(has("MODES "), "child bf_modes draws its modes page")
  S.run(EVT_VIRTUAL_EXIT)
  ticks(2)
  check(has("BF-Tools") and has("back: Modes"), "EXIT from modes returns to root")

  -- EXIT on root menu leaves Tools
  check(S.run(EVT_VIRTUAL_EXIT) == 1, "EXIT on root menu quits to Tools")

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
