-- wtshtf.lua  v1  (WTSHTF launcher — tools under /SCRIPTS/TOOLS/WTSHTF/)
-- TNS|WTSHTF|TNE
-- EdgeTX 2.10.x Tools entry. Shows a menu and runs the picked script via
-- loadScript(), forwarding events and init/exit. EXIT inside a tool returns
-- to this menu; EXIT on this menu leaves Tools.

local BASE = "/SCRIPTS/TOOLS/WTSHTF/"

local TOOLS = {
  { file = "bf_idle.lua",     label = "Motor idle", desc = "Scan minimal motor idle" },
  { file = "bf_blackbox.lua", label = "Blackbox",   desc = "Blackbox logs & USB MSC" },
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
    while sizeText(string.sub(s, 1, n)) + DOT > W - 2 do n = n - 1 end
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
local sel, top = 1, 1
local child, childIdx = nil, nil
local msg, msgUntil = "", 0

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

local function clampTop()
  if sel < top then top = sel end
  if sel >= top + ROWS then top = sel - ROWS + 1 end
  if top < 1 then top = 1 end
  if top > #TOOLS then top = math.max(1, #TOOLS - ROWS + 1) end
end

local function drawMenu()
  lcd.clear()
  dtext(0, "WTSHTF")
  for r = 1, ROWS do
    local i = top + r - 1
    if i > #TOOLS then break end
    local t = TOOLS[i]
    local prefix = (i == sel) and "> " or "  "
    dtext(r * LINE, prefix .. t.label)
  end
  local cur = TOOLS[sel]
  dtext(BOT - LINE, cur and cur.desc or "")
  local foot
  if now() < msgUntil then foot = msg else foot = "Dial=select ENT=run" end
  dtext(BOT, foot)
end

local function doExitChild()
  local c = child
  child = nil
  childIdx = nil
  if c then
    if type(c.exit) == "function" then pcall(c.exit) end
    c = nil
    if type(collectgarbage) == "function" then pcall(collectgarbage, "collect") end
  end
end

local function launch(idx)
  local t = TOOLS[idx]
  if not t then return end
  local loader = loadScript
  if type(loader) ~= "function" then
    msgNow("no loadScript")
    return
  end
  local ok, f = pcall(loader, BASE .. t.file)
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
  childIdx = idx
  if type(mod.init) == "function" then
    local ok3 = pcall(mod.init)
    if not ok3 then
      doExitChild()
      msgNow("init error: " .. t.label)
      return
    end
  end
end

-- ---------------- lifecycle ----------------
function init()
  sel = 1
  top = 1
  child = nil
  childIdx = nil
  msg, msgUntil = "", 0
  clampTop()
end

function run(event, touchState)
  if child then
    local ok, res = pcall(child.run, event, touchState)
    if not ok then
      doExitChild()
      msgNow("tool error")
      drawMenu()
    elseif res and res ~= 0 then
      local lab = (childIdx and TOOLS[childIdx] and TOOLS[childIdx].label) or ""
      doExitChild()
      if lab ~= "" then msgNow("back: " .. lab) end
      drawMenu()
    end
    return 0
  end

  if event == EV_EXIT then
    return 1
  elseif (EV_NEXT and event == EV_NEXT) or (EV_NEXT_REPT and event == EV_NEXT_REPT) then
    sel = (sel % #TOOLS) + 1
    clampTop()
  elseif (EV_PREV and event == EV_PREV) or (EV_PREV_REPT and event == EV_PREV_REPT) then
    sel = ((sel - 2) % #TOOLS) + 1
    clampTop()
  elseif event == EV_ENTER then
    launch(sel)
    if child then return 0 end
  end

  drawMenu()
  return 0
end

function exit()
  doExitChild()
end

return { init = init, run = run, exit = exit }
