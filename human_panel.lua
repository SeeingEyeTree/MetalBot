-- human_panel.lua -- buttons + unit markers for bar_framework/human_takeover.lua (candidates/CORE_T1G_HUMAN): hand units to yourself, hand them back to the bot.
-- Shows nothing unless the unit controller published WG.HumanTakeover.Take (only the *_HUMAN bots do), so it is harmless with any other bot deployed.
--   TAKE SELECTED          the selected units (army, cons, rez bots, ...) become yours (the bot stops ordering them)
--   GIVE SELECTED TO BOT   the selected units go back to the bot
--   GIVE ALL TO BOT        everything you hold goes back to the bot
--   TAKE ALL ARMY          every army unit becomes yours (the bot keeps the economy)
--   TAKE ALL CONS          every con and rez bot becomes yours (not the commander)
--   AUTO-TAKE ON / OFF     a unit you give an order to (normal UI order) becomes yours; OFF = only units you took with the buttons / commands
-- Your units carry a yellow ring on the ground.  Text commands (bindable): /mine /bot /botall /mineall /htauto /htstatus.

local widget = widget
local Spring = Spring

function widget:GetInfo()
    return {
        name    = "Human Panel",
        desc    = "Hand units to yourself / back to the bot (human_takeover)",
        author  = "MetalBot",
        date    = "2026",
        license = "GNU GPL, v3 or later",
        layer   = 100002,
        enabled = true
    }
end

local BTN_W, BTN_H, GAP = 190, 26, 4
local MARGIN_R, TOP_FRAC = 8, 0.40
local MAX_RINGS = 500
local vsx, vsy = Spring.GetViewGeometry()
local rects = {}                                 -- { act, label, x0, y0, x1, y1 }
-- (2026-11-25, user: "it seems to lag very badly": the layout and the header string were rebuilt every drawn frame -- ~850k of garbage; now only
-- when the screen size, the auto switch or the count changes)
local layoutKey, header, headerN = nil, nil, nil

local function HT()
    local st = WG and WG.HumanTakeover
    return (st and st.Take) and st or nil       -- Take is set by HT.Install in the unit controller
end

local function Act(a)
    local st = HT(); if not st then return end
    if a == "take" then st.Take(Spring.GetSelectedUnits())
    elseif a == "give" then st.Give(Spring.GetSelectedUnits())
    elseif a == "giveall" then st.GiveAll()
    elseif a == "takeall" then st.TakeAll()
    elseif a == "takecons" then st.TakeBuilders()
    elseif a == "auto" then st.SetAuto(not st.auto) end
end

local function Layout(st)
    rects = {}
    local x1 = vsx - MARGIN_R
    local x0 = x1 - BTN_W
    local y = vsy * TOP_FRAC
    local items = {
        { "take", "TAKE SELECTED" },
        { "give", "GIVE SELECTED TO BOT" },
        { "giveall", "GIVE ALL TO BOT" },
        { "takeall", "TAKE ALL ARMY" },
        { "takecons", "TAKE ALL CONS" },
        { "auto", "AUTO-TAKE " .. (st.auto and "ON" or "OFF") },
    }
    for _, it in ipairs(items) do
        rects[#rects + 1] = { act = it[1], label = it[2], x0 = x0, x1 = x1, y1 = y, y0 = y - BTN_H }
        y = y - BTN_H - GAP
    end
end

function widget:ViewResize(x, y) vsx, vsy = x, y; layoutKey = nil end

local function Hit(x, y)
    for _, r in ipairs(rects) do
        if x >= r.x0 and x <= r.x1 and y >= r.y0 and y <= r.y1 then return r end
    end
end

function widget:IsAbove(x, y) return HT() ~= nil and Hit(x, y) ~= nil end

function widget:MousePress(x, y, button)
    if not HT() then return false end
    local r = button == 1 and Hit(x, y)
    if r then Act(r.act); return true end
    return false
end

function widget:DrawScreen()
    local st = HT()
    if not st then return end
    local key = (st.auto and "1" or "0")
    if key ~= layoutKey then Layout(st); layoutKey = key end
    if st.n ~= headerN then headerN = st.n; header = string.format("HUMAN  (%d yours)", st.n or 0) end
    local mx, my = Spring.GetMouseState()
    local top, bot = rects[1], rects[#rects]
    gl.Color(0, 0, 0, 0.55)
    gl.Rect(top.x0 - 6, bot.y0 - 6, top.x1 + 6, top.y1 + 22)
    gl.Color(1, 1, 1, 1)
    gl.Text(header, top.x0, top.y1 + 6, 14, "o")
    for _, r in ipairs(rects) do
        if r.act == "auto" and st.auto then gl.Color(0.15, 0.55, 0.2, 0.9)
        elseif mx >= r.x0 and mx <= r.x1 and my >= r.y0 and my <= r.y1 then gl.Color(0.35, 0.35, 0.45, 0.9)
        else gl.Color(0.18, 0.18, 0.22, 0.85) end
        gl.Rect(r.x0, r.y0, r.x1, r.y1)
        gl.Color(1, 1, 1, 1)
        gl.Text(r.label, r.x0 + 8, r.y0 + 7, 14, "o")
    end
end

-- a yellow ring under each of your units
function widget:DrawWorld()
    local st = HT()
    if not st or not next(st.owned) then return end
    gl.Color(1, 0.85, 0.1, 0.9)
    gl.LineWidth(2)
    local n = 0
    for uid in pairs(st.owned) do
        n = n + 1
        if n > MAX_RINGS then break end
        local x, y, z = Spring.GetUnitPosition(uid)
        if x and Spring.IsUnitVisible(uid, 0, false) ~= false then
            local r = (Spring.GetUnitRadius(uid) or 24) + 6
            gl.DrawGroundCircle(x, y, z, r, 16)
        end
    end
    gl.LineWidth(1)
    gl.Color(1, 1, 1, 1)
end
