-- order_log.lua -- replay analysis widget (2026-11-24, user: "quantify the difference between how the bot is controlling its units and how the
-- humans are doing it ... take a closer look at individual orders and group orders and the state of the map").
-- Loaded by `replay_logs.py --extra order_log.lua` into a replay playback (a full-view spectator: it sees BOTH teams).  Writes "[OL]" rows:
--   [OL] B f team uid def [u]                      an armed mobile unit finished (u = an UNARMED air scout, tracked for tempo; 2026-11-24)
--   [OL] C f team uid def cmd x z tgt opts         an order to an armed mobile unit (x z: the position or the target's; tgt: target unit or -)
--   [OL] S f team uid def x z hp                   every PERIOD frames: every armed mobile unit (hp = health fraction)
--   [OL] D f team uid def eco army static cmdr     damage this unit dealt in the last PERIOD frames, by what it hit
--   [OL] K f team uid def x z ateam auid adef      a unit died (any unit; the killer if known)
--   [OL] DX f calls no_attacker                   UnitDamaged callins seen in the last minute, and how many had no attacker (diagnostic:
--                                                  D rows never fired in a playback, 2026-11-24)
-- `python order_report.py <infolog.txt> --team N` reads them.
function widget:GetInfo()
    return { name = "MetalBot Order Log", desc = "replay analysis: orders, positions, damage, deaths of both teams", author = "MetalBot",
             date = "2026", license = "GNU GPL v3", layer = 0, enabled = true }
end

local PERIOD = 150
local armed = {}       -- defID -> true for armed mobile non-builders, and unarmed air scouts (unarmedScout[defID] = true)
local unarmedScout = {}
local dmgCalls, dmgNoAtt = 0, 0
local cls = {}         -- defID -> "eco" | "army" | "static" | "cmdr"
local dmg = {}         -- attacker uid -> { team, def, eco, army, static, cmdr }

local function Classify()
    for id, d in pairs(UnitDefs) do
        local hasW = d.weapons and #d.weapons > 0
        local mobile = (d.speed or 0) > 0 and not d.isBuilding
        if d.customParams and d.customParams.iscommander then cls[id] = "cmdr"
        elseif hasW and mobile and not d.isBuilder then cls[id] = "army"; armed[id] = true
        elseif mobile and d.canFly and not d.isBuilder and not (d.transportCapacity and d.transportCapacity > 0) and (d.metalCost or 0) <= 150 then
            cls[id] = "eco"; armed[id] = true; unarmedScout[id] = true     -- corfink / armpeep: scouts make tempo too (user)
        elseif hasW and not mobile then cls[id] = "static"
        else cls[id] = "eco" end                    -- builders, nanos, mexes, winds, labs, radars ...
    end
end

local function Echo(s) Spring.Echo("[OL] " .. s) end

function widget:Initialize() Classify() end

function widget:UnitFinished(uid, def, team)
    if armed[def] then Echo(string.format("B %d %d %d %s%s", Spring.GetGameFrame(), team, uid, UnitDefs[def].name, unarmedScout[def] and " u" or "")) end
end

function widget:UnitCommand(uid, def, team, cmd, params, opts)
    if not armed[def] then return end
    local x, z, tgt = "-", "-", "-"
    if params then
        if #params >= 3 then x, z = math.floor(params[1]), math.floor(params[3])
        elseif #params == 1 then
            tgt = params[1]
            local tx, _, tz = Spring.GetUnitPosition(params[1])
            if tx then x, z = math.floor(tx), math.floor(tz) end
        end
    end
    local o = type(opts) == "table" and ((opts.shift and "s" or "") .. (opts.ctrl and "c" or "") .. (opts.alt and "a" or "") .. (opts.right and "r" or "")) or tostring(opts)
    Echo(string.format("C %d %d %d %s %d %s %s %s %s", Spring.GetGameFrame(), team, uid, UnitDefs[def].name, cmd, x, z, tostring(tgt), o ~= "" and o or "-"))
end

function widget:UnitDamaged(uid, def, team, damage, paralyzer, wdef, proj, aid, adef, ateam)
    dmgCalls = dmgCalls + 1
    if not aid then dmgNoAtt = dmgNoAtt + 1 end
    if not aid or not adef or paralyzer or (ateam and Spring.AreTeamsAllied(team, ateam)) then return end
    local r = dmg[aid]
    if not r then r = { team = ateam, def = adef, eco = 0, army = 0, static = 0, cmdr = 0 }; dmg[aid] = r end
    local c = cls[def] or "eco"
    r[c] = r[c] + math.min(damage, (UnitDefs[def] and UnitDefs[def].health) or damage)
end

function widget:UnitDestroyed(uid, def, team, aid, adef, ateam)
    local x, _, z = Spring.GetUnitPosition(uid)
    Echo(string.format("K %d %d %d %s %d %d %s %s %s", Spring.GetGameFrame(), team, uid, UnitDefs[def] and UnitDefs[def].name or "?",
        x and math.floor(x) or -1, z and math.floor(z) or -1, tostring(ateam or "-"), tostring(aid or "-"), adef and UnitDefs[adef] and UnitDefs[adef].name or "-"))
end

function widget:GameFrame(f)
    if f % PERIOD ~= 0 then return end
    for _, uid in ipairs(Spring.GetAllUnits()) do
        local def = Spring.GetUnitDefID(uid)
        if def and armed[def] then
            local x, _, z = Spring.GetUnitPosition(uid)
            local hp, mhp, _, _, bp = Spring.GetUnitHealth(uid)
            if x and (bp or 1) >= 1 then
                Echo(string.format("S %d %d %d %s %d %d %.2f", f, Spring.GetUnitTeam(uid), uid, UnitDefs[def].name, x, z, (hp and mhp and mhp > 0) and hp / mhp or 1))
            end
        end
    end
    for aid, r in pairs(dmg) do
        Echo(string.format("D %d %d %d %s %d %d %d %d", f, r.team or -1, aid, UnitDefs[r.def] and UnitDefs[r.def].name or "?", r.eco, r.army, r.static, r.cmdr))
    end
    dmg = {}
    if f % 1800 == 0 then
        Echo(string.format("DX %d %d %d", f, dmgCalls, dmgNoAtt))
        dmgCalls, dmgNoAtt = 0, 0
    end
end
