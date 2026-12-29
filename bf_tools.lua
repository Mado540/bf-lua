-- bf_tools.lua  v1  (BF-Tools launcher — tools under BFTOOLS/ and WTSHTF/)
-- TNS|BF-Tools|TNE
-- EdgeTX 2.10.x Tools entry. Shows a menu and runs the picked script via
-- loadScript(), forwarding events and init/exit. EXIT inside a tool returns
-- to this menu; EXIT in a submenu returns to the root menu; EXIT on the root
-- menu leaves Tools.

local BASE = "/SCRIPTS/TOOLS/"
local DIR_TOOLS = "BFTOOLS/"
local DIR_WTSHTF = "WTSHTF/"

local ROOT = {
  { dir = DIR_TOOLS, file = "bf_probe.lua", label = "Probe",  desc = "Info, motors, map" },
  { dir = DIR_TOOLS, file = "bf_modes.lua", label = "Modes",  desc = "Mode ranges editor" },
  { label = "WTSHTF", desc = "Emergency tools", group = {
    { dir = DIR_WTSHTF, file = "bf_idle.lua",     label = "Motor idle", desc = "Scan minimal motor idle" },
    { dir = DIR_WTSHTF, file = "bf_blackbox.lua", label = "Blackbox",   desc = "Blackbox logs & USB MSC" },
  } },
}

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
    while n > 0 and sizeText(string.sub(s, 1, n)) + DOT > W - 2 do n = n - 1 end
    s = string.sub(s, 1, n) .. ".."
  end
  return s
end
local function dtext(y, s)
  lcd.drawText(0, y, fit(s), FONT)
end

-- ---------------- events (captured at load; missing constants stay nil) ----
local EV_EXIT = EVT_VIRTUAL_EXIT
local EV_ENTER = EVT_VIRTUAL_ENTER
local EV_NEXT = EVT_VIRTUAL_NEXT
local EV_PREV = EVT_VIRTUAL_PREV
local EV_NEXT_REPT = EVT_VIRTUAL_NEXT_REPT
local EV_PREV_REPT = EVT_VIRTUAL_PREV_REPT

-- ---------------- state ----------------
local menus = {}
local child, childLabel = nil, nil
local msg, msgUntil = "", 0

local function newMenu(list, title)
  return { list = list, title = title, sel = 1, top = 1, back = nil }
end

local function cur()
  return menus[#menus]
end

local function now()
  local t = tonumber(getTime())
  if not t then t = 0 end
  return t
end

local function msgNow(s)
  msg = tostring(s)
  msgUntil = now() + 200
end

local ROWS = math.floor((BOT - 2 * LINE) / LINE)
if ROWS < 1 then ROWS = 1 end

local function clampTop(m)
  local n = #m.list
  if m.sel < 1 then m.sel = 1 end
  if m.sel > n then m.sel = n end
  if m.sel < m.top then m.top = m.sel end
  if m.sel >= m.top + ROWS then m.top = m.sel - ROWS + 1 end
  if m.top < 1 then m.top = 1 end
  if m.top > n - ROWS + 1 then m.top = math.max(1, n - ROWS + 1) end
end

local function drawMenu()
  local m = cur()
  lcd.clear()
  dtext(0, m.title)
  for r = 1, ROWS do
    local i = m.top + r - 1
    if i > #m.list then break end
    local t = m.list[i]
    local prefix = (i == m.sel) and "> " or "  "
    dtext(r * LINE, prefix .. t.label)
  end
  local curItem = m.list[m.sel]
  dtext(BOT - LINE, curItem and curItem.desc or "")
  local foot
  if now() < msgUntil then foot = msg
  elseif curItem and curItem.group then foot = "Dial=select ENT=open"
  else foot = "Dial=select ENT=run" end
  dtext(BOT, foot)
end

local function doExitChild()
  local c = child
  child = nil
  childLabel = nil
  if c then
    if type(c.exit) == "function" then pcall(c.exit) end
    c = nil
    if type(collectgarbage) == "function" then pcall(collectgarbage, "collect") end
  end
end

local function launch(t)
  if not t or not t.file then return end
  local loader = loadScript
  if type(loader) ~= "function" then
    msgNow("no loadScript")
    return
  end
  local path = BASE .. (t.dir or "") .. t.file
  local ok, f = pcall(loader, path)
  if not ok or type(f) ~= "function" then
    msgNow("load failed: " .. t.label)
    return
  end
  local ok2, mod = pcall(f)
  if not ok2 or type(mod) ~= "table" or type(mod.run) ~= "function" then
    msgNow("bad script: " .. t.label)
    return
  end
  child = mod
  childLabel = t.label
  if type(mod.init) == "function" then
    local ok3 = pcall(mod.init)
    if not ok3 then
      doExitChild()
      msgNow("init error: " .. t.label)
      return
    end
  end
end

local function openGroup(t)
  local m = cur()
  local sub = newMenu(t.group, t.label)
  sub.back = { sel = m.sel, top = m.top }
  menus[#menus + 1] = sub
  clampTop(sub)
end

-- ---------------- lifecycle ----------------
function init()
  menus = { newMenu(ROOT, "BF-Tools") }
  child = nil
  childLabel = nil
  msg, msgUntil = "", 0
  clampTop(cur())
end

function run(event, touchState)
  if child then
    local ok, res = pcall(child.run, event, touchState)
    if not ok then
      local lab = childLabel or ""
      doExitChild()
      msgNow("tool error")
      if lab ~= "" then msg = msg .. ": " .. lab; msgUntil = now() + 200 end
      drawMenu()
    elseif res and res ~= 0 then
      local lab = childLabel or ""
      doExitChild()
      if lab ~= "" then msgNow("back: " .. lab) end
      drawMenu()
    end
    return 0
  end

  local m = cur()
  if event == EV_EXIT then
    if #menus > 1 then
      menus[#menus] = nil
      local p = cur()
      if m.back then p.sel = m.back.sel; p.top = m.back.top end
      clampTop(p)
      drawMenu()
      return 0
    end
    return 1
  elseif (EV_NEXT and event == EV_NEXT) or (EV_NEXT_REPT and event == EV_NEXT_REPT) then
    m.sel = (m.sel % #m.list) + 1
    clampTop(m)
  elseif (EV_PREV and event == EV_PREV) or (EV_PREV_REPT and event == EV_PREV_REPT) then
    m.sel = ((m.sel - 2) % #m.list) + 1
    clampTop(m)
  elseif event == EV_ENTER then
    local t = m.list[m.sel]
    if t and t.group then
      openGroup(t)
    else
      launch(t)
      if child then return 0 end
    end
  end

  drawMenu()
  return 0
end

function exit()
  doExitChild()
end

return { init = init, run = run, exit = exit }
