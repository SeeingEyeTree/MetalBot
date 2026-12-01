-- bar_framework/human_takeover.lua
-- HUMAN TAKEOVER (2026-11-24, user: "the bot normally controls units but if I give an army unit an order it is released and it will not try and give
-- it an order"; 2026-11-25 rewrite: "a way to hand off units to me and a way to hand them back off to the bot ... not a way to hand all the units back"):
-- a person plays alongside the bot on the bot's own team.  A unit is either the BOT'S (default) or the PERSON'S.  A person's unit gets no order
-- from the bot until it is handed back.  Builders (cons, rez bots) stay the bot's unless explicitly taken; nanos and labs cannot be taken.
--
-- Handing units over:
--   * automatic (AUTO, default on): the moment the person gives an army unit an order from the UI it is theirs (CommandNotify: the selection).
--     BAR's formation / line-drag widgets give orders through Lua, which CommandNotify never sees: for those, take the units first (below).
--   * explicit:   /mine  or  /take      the selected units become the person's        (panel: TAKE SELECTED)
--                 /mineall              every army unit becomes the person's           (panel: TAKE ALL ARMY)
--                 /minecons             every con and rez bot (not the commander)      (panel: TAKE ALL CONS)
--     /mine and the panel's TAKE SELECTED take ANY mobile unit you have selected: cons, rez bots, the commander.  The automatic take (ordering a
--     unit) is army only, so building with your cons does not hand them over by accident.  A con you take is let go by the con broker (its job
--     is re-staffed from the free cons) and its rez / army duty is dropped.
--   * handing back:
--                 /bot  or  /botunits   the selected units go back to the bot          (panel: GIVE SELECTED TO BOT)
--                 /botall               every unit goes back to the bot                (panel: GIVE ALL TO BOT)
--   * ALWAYS MINE (a unit type that is yours the moment it is built, so you do not /mine every one: "control Tigers to show how they should be played"):
--                 /always            the types of the selected units       /always tiger   a type by internal name or display name (case ignored)
--                 /always off tiger  stop     /always clear   stop all     /always list   show them
--                 Existing units of the type are taken at once.  A bot made with  derive_human.py --always corkarg,tiger  starts with them flagged.
--                 Handing a unit back (/bot, /botall) is not undone until the next one of the type is built.
--   * /htauto [on|off]  switches the automatic take; /htstatus prints the counts.
-- Bind keys with BAR's  /bind  e.g.  /bind Ctrl+b luaui botall   (a widget TextCommand runs for "luaui <cmd>" too).
-- The panel (human_panel.lua, a separate widget) shows the same actions as buttons and rings the person's units.
--
-- How (three layers):
--   1. Every controller widget wraps Spring and VFS first thing (M.Wrap): the widget and every module it includes (VFS.Include is wrapped so nested
--      includes keep it) see a Spring whose GiveOrderToUnit / ...Array / ...Map drop the person's units.  Per widget, NOT the global Spring: BAR's
--      own UI widgets (formation drags, ...) give the person's orders through Lua and must keep working.
--   2. army_broker refuses claims on them and click_army leaves them out of its groups (WG.HumanTakeover.owned), so the planners do not count
--      units they cannot command.  Every hand-over bumps WG.HumanTakeover.gen[unit]; the broker drops its duty record for the unit then, so a unit
--      handed back is ordered afresh (it would otherwise be "already doing the right thing" and stay where the person left it).
--   3. WG.HumanTakeover.Take / Give / GiveAll / TakeAll are the one API (commands, panel and other widgets all use it).
-- Included modules see the state as the global HUMAN_TAKEOVER (only in this include env: in LuaUI's globals it is nil, so other bots are untouched).
-- State toggles (fire state, move state, repeat, on/off, cloak, ...) do not count as taking a unit.
-- Used by candidates/CORE_T1G_HUMAN (all three controllers call M.Wrap; the unit controller calls M.Install).

local M = {}

local function State(WG)
    local st = WG.HumanTakeover
    if not st then
        st = { owned = {}, n = 0, gen = {}, seq = 0, auto = true }
        WG.HumanTakeover = st
    end
    st.gen, st.seq = st.gen or {}, st.seq or 0
    if st.auto == nil then st.auto = true end
    return st
end
M.State = State

-- -> Spring, VFS for the widget: orders to the person's units are dropped, and every include sees the same Spring
function M.Wrap(S, V, WG)
    local st = State(WG)
    local owned = st.owned
    -- (2026-11-25, user: "it lags very badly with the human controller": every Spring.X and every global in every framework module went through an
    -- __index hop -- eco_sim CORE_v5 12 min: bot Lua 12.6 s, CORE_v5_HUMAN 21.8 s with the same calls.  The tables are COPIED once instead; the
    -- __index stays only as the fallback for anything added later.)
    local P = setmetatable({}, { __index = S })
    for k, v in pairs(S) do P[k] = v end
    -- dropped orders to the person's units, counted by the calling file (1 in 10 sampled for the file), logged once a game-minute ([HT] dropped):
    -- a module that re-orders a unit every frame because its order never takes is the lag to look for (2026-11-25)
    st.dropN, st.dropBy, st.dropSeq = st.dropN or 0, st.dropBy or {}, st.dropSeq or 0
    local function Drop()
        st.dropN = st.dropN + 1
        st.dropSeq = st.dropSeq + 1
        if st.dropSeq % 10 == 0 and debug and debug.getinfo then
            local i = debug.getinfo(3, "S")
            local src = i and (i.short_src or i.source) or "?"
            src = src:match("([^/\\]+)%.lua") or src
            st.dropBy[src] = (st.dropBy[src] or 0) + 10
        end
        local f = S.GetGameFrame and S.GetGameFrame() or 0
        if f - (st.dropLogF or -1e9) >= 1800 then
            st.dropLogF = f
            local parts = {}
            for k, v in pairs(st.dropBy) do parts[#parts + 1] = k .. "=" .. v end
            table.sort(parts)
            S.Echo(string.format("[HT] %d:%02d dropped %d orders to the person's %d unit(s) in the last minute: %s", math.floor(f / 1800), math.floor(f / 30) % 60,
                st.dropN, st.n or 0, table.concat(parts, " ")))
            st.dropN, st.dropBy = 0, {}
        end
        return false
    end
    P.GiveOrderToUnit = function(u, ...) if owned[u] then return Drop() end return S.GiveOrderToUnit(u, ...) end
    P.GiveOrderArrayToUnit = function(u, ...) if owned[u] then return Drop() end return S.GiveOrderArrayToUnit(u, ...) end
    local function keep(list)
        if not next(owned) then return list end
        local out = {}
        for i = 1, #list do if not owned[list[i]] then out[#out + 1] = list[i] end end
        return out
    end
    P.GiveOrderToUnitArray = function(list, ...)
        local l = keep(list or {})
        if #l == 0 then return false end
        return S.GiveOrderToUnitArray(l, ...)
    end
    P.GiveOrderArrayToUnitArray = function(list, ...)
        local l = keep(list or {})
        if #l == 0 then return false end
        return S.GiveOrderArrayToUnitArray(l, ...)
    end
    P.GiveOrderToUnitMap = function(map, ...)
        local out = {}
        for u, v in pairs(map or {}) do if not owned[u] then out[u] = v end end
        return S.GiveOrderToUnitMap(out, ...)
    end
    local G = (getfenv and getfenv(0)) or _G
    local V2 = setmetatable({}, { __index = V })
    local inc = setmetatable({}, { __index = G })
    for k, v in pairs(G) do inc[k] = v end                    -- (copied: see above)
    inc.Spring, inc.HUMAN_TAKEOVER = P, st                    -- (army_broker / click_army read HUMAN_TAKEOVER)
    inc.VFS = V2
    V2.Include = function(f, env, mode) return V.Include(f, env or inc, mode) end
    return P, V2
end

local STATE_CMDS = {}
for _, name in ipairs({ "FIRE_STATE", "MOVE_STATE", "REPEAT", "ONOFF", "CLOAK", "IDLEMODE", "TRAJECTORY", "AUTOREPAIRLEVEL",
                         "SELFD", "WAIT", "GROUPSELECT", "GROUPADD", "GROUPCLEAR", "SET_WANTED_MAX_SPEED", "STOCKPILE" }) do
    if CMD and CMD[name] then STATE_CMDS[CMD[name]] = true end
end

-- a mobile combat unit: not a builder, not a factory (the automatic take and /mineall use this)
local armyMemo = {}
local function IsArmy(defID)
    local a = armyMemo[defID]
    if a == nil then
        local d = UnitDefs[defID]
        a = d ~= nil and (d.canMove or d.isMobile or (d.speed or 0) > 0) and not d.isBuilder and not d.isFactory and true or false
        armyMemo[defID] = a
    end
    return a
end

-- a mobile builder (con, rez bot) that is not a commander: /minecons.  Explicit takes (/mine, the panel) accept any mobile non-factory unit.
local function IsMobileBuilder(defID)
    local d = UnitDefs[defID]
    return d ~= nil and d.isBuilder and (d.canMove or d.isMobile or (d.speed or 0) > 0) and not d.isFactory
       and not (d.customParams and d.customParams.iscommander) and true or false
end
local function IsMobile(defID)
    local d = UnitDefs[defID]
    return d ~= nil and (d.canMove or d.isMobile or (d.speed or 0) > 0) and not d.isFactory and true or false
end

-- ── the one API ───────────────────────────────────────────────────────────────

local function Bump(st, uid) st.seq = st.seq + 1; st.gen[uid] = st.seq end

-- the person's units: list of unit ids -> number newly taken.  what: nil = army only (automatic take), "any" = any mobile unit (explicit take:
-- cons and rez bots too), "builders" = mobile builders except commanders
function M.Take(st, list, myTeam, what)
    local ok = (what == "any" and IsMobile) or (what == "builders" and IsMobileBuilder) or IsArmy
    local n = 0
    for _, uid in ipairs(list or {}) do
        local defID = Spring.GetUnitDefID(uid)
        if defID and not st.owned[uid] and Spring.GetUnitTeam(uid) == myTeam and ok(defID) then
            st.owned[uid] = Spring.GetGameFrame(); st.n = st.n + 1; n = n + 1
            Bump(st, uid)
        end
    end
    return n
end

-- back to the bot: list of unit ids -> number given back
function M.Give(st, list)
    local n = 0
    for _, uid in ipairs(list or {}) do
        if st.owned[uid] then
            st.owned[uid] = nil; st.n = st.n - 1; n = n + 1
            Bump(st, uid)
        end
    end
    return n
end

function M.GiveAll(st)
    local list = {}
    for uid in pairs(st.owned) do list[#list + 1] = uid end
    return M.Give(st, list)
end

function M.TakeAll(st, myTeam, what)
    return M.Take(st, Spring.GetTeamUnits(myTeam) or {}, myTeam, what)
end

-- the unit controller: CommandNotify takes the person's army units (AUTO), UnitDestroyed forgets them (ids are reused), the text commands hand units over
function M.Install(widget, WG, opts)
    local st = State(WG)
    st.always = st.always or {}                     -- [defID] = true: units of this type are the person's from the moment they are built
    local myTeam = Spring.GetMyTeamID()
    local function Say(fmt, ...) Spring.Echo("[HT] " .. string.format(fmt, ...)) end

    -- the API other widgets (human_panel.lua) call; every entry says what it did
    st.Take = function(list) local n = M.Take(st, list, myTeam, "any"); Say("%d unit(s) taken by the player (%d in all)", n, st.n); return n end
    st.Give = function(list) local n = M.Give(st, list); Say("%d unit(s) given back to the bot (%d still the player's)", n, st.n); return n end
    st.GiveAll = function() local n = M.GiveAll(st); Say("ALL given back to the bot: %d unit(s) (%d still the player's)", n, st.n); return n end
    st.TakeAll = function() local n = M.TakeAll(st, myTeam); Say("ALL army taken by the player: %d unit(s) (%d in all)", n, st.n); return n end
    st.TakeBuilders = function() local n = M.TakeAll(st, myTeam, "builders"); Say("ALL cons / rez bots taken by the player: %d unit(s) (%d in all)", n, st.n); return n end
    -- unit types: name = internal name or display name -> the defIDs it matches
    local function DefsNamed(name)
        local out, low = {}, tostring(name):lower()
        for id, d in pairs(UnitDefs) do
            if type(id) == "number" and (tostring(d.name):lower() == low or tostring(d.humanName or ""):lower() == low) then out[#out + 1] = id end
        end
        return out
    end
    local function TakeType(defID)
        local list = {}
        for _, uid in ipairs(Spring.GetTeamUnitsByDefs and Spring.GetTeamUnitsByDefs(myTeam, defID) or {}) do list[#list + 1] = uid end
        return M.Take(st, list, myTeam, "any")
    end
    st.Always = function(on, defIDs)
        local names, taken = {}, 0
        for _, id in ipairs(defIDs) do
            st.always[id] = on and true or nil
            names[#names + 1] = UnitDefs[id].name .. (UnitDefs[id].humanName and (" (" .. UnitDefs[id].humanName .. ")") or "")
            if on then taken = taken + TakeType(id) end
        end
        Say("always %s: %s%s", on and "MINE" or "released", #names > 0 and table.concat(names, ", ") or "(no such unit)", on and (" -- %d existing unit(s) taken"):format(taken) or "")
    end
    st.AlwaysSelected = function(on)
        local seen, ids = {}, {}
        for _, uid in ipairs(Spring.GetSelectedUnits() or {}) do
            local id = Spring.GetUnitDefID(uid)
            if id and not seen[id] and Spring.GetUnitTeam(uid) == myTeam then seen[id] = true; ids[#ids + 1] = id end
        end
        st.Always(on, ids)
    end
    st.AlwaysList = function()
        local names = {}
        for id in pairs(st.always) do names[#names + 1] = UnitDefs[id].name end
        table.sort(names)
        Say("always mine: %s", #names > 0 and table.concat(names, ", ") or "(none)")
    end
    for _, n in ipairs(opts and opts.ALWAYS or {}) do
        local ids = DefsNamed(n)
        if #ids == 0 then Say("ALWAYS: no unit called '%s'", tostring(n)) end
        for _, id in ipairs(ids) do st.always[id] = true end
    end
    local oldUF = widget.UnitFinished
    widget.UnitFinished = function(self, uid, defID, team, ...)
        if st.always[defID] and team == myTeam and not st.owned[uid] then
            local ok, err = pcall(M.Take, st, { uid }, myTeam, "any")
            if not ok then Spring.Echo("[HT] always-take failed: " .. tostring(err)) end
        end
        if oldUF then return oldUF(self, uid, defID, team, ...) end
    end
    st.SetAuto = function(on) st.auto = on and true or false; Say("automatic take on order: %s", st.auto and "ON" or "OFF") end

    local oldCN = widget.CommandNotify
    widget.CommandNotify = function(self, cmdID, cmdParams, cmdOpts, ...)
        if st.auto and cmdID and cmdID >= 0 and not STATE_CMDS[cmdID] then
            local ok, n = pcall(M.Take, st, Spring.GetSelectedUnits() or {}, myTeam)   -- (a failure here must never remove the controller)
            if ok and n and n > 0 then Say("%d unit(s) taken over by the player (%d in all)", n, st.n)
            elseif not ok then Spring.Echo("[HT] take failed: " .. tostring(n)) end
        end
        if oldCN then return oldCN(self, cmdID, cmdParams, cmdOpts, ...) end
        return false
    end
    local function Forget(uid)
        if st.owned[uid] then st.owned[uid] = nil; st.n = st.n - 1 end
        st.gen[uid] = nil
    end
    local oldUD = widget.UnitDestroyed
    widget.UnitDestroyed = function(self, uid, ...)
        Forget(uid)
        if oldUD then return oldUD(self, uid, ...) end
    end
    local oldUG = widget.UnitGiven
    widget.UnitGiven = function(self, uid, ...)
        Forget(uid)
        if oldUG then return oldUG(self, uid, ...) end
    end
    local oldTC = widget.TextCommand
    widget.TextCommand = function(self, command, ...)
        local c = (command or ""):gsub("^%s+", ""):gsub("%s+$", "")
        if c == "mine" or c == "take" then st.Take(Spring.GetSelectedUnits()); return true end
        if c == "bot" or c == "botunits" then st.Give(Spring.GetSelectedUnits()); return true end
        if c == "botall" then st.GiveAll(); return true end
        if c == "mineall" then st.TakeAll(); return true end
        local al = c:match("^always%s*(.*)$")
        if al then
            if al == "" then st.AlwaysSelected(true)
            elseif al == "list" then st.AlwaysList()
            elseif al == "clear" then st.always = {}; Say("always mine: cleared")
            elseif al == "off" then st.AlwaysSelected(false)
            elseif al:match("^off%s+%S") then st.Always(false, DefsNamed(al:match("^off%s+(.-)$")))
            else st.Always(true, DefsNamed(al)) end
            return true
        end
        if c == "minecons" then st.TakeBuilders(); return true end
        local a = c:match("^htauto%s*(%a*)$")
        if a then
            if a == "on" then st.SetAuto(true) elseif a == "off" then st.SetAuto(false) else st.SetAuto(not st.auto) end
            return true
        end
        if c == "htstatus" then
            Say("%d unit(s) are the player's; automatic take %s", st.n, st.auto and "ON" or "OFF")
            return true
        end
        if oldTC then return oldTC(self, command, ...) end
        return false
    end
end

return M
