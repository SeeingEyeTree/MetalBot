-- unit_micro_log.lua -- replay analysis widget (2026-11-25, user: "Try and capture how I was controlling the tigers").
-- Loaded by `replay_logs.py --extra unit_micro_log.lua` into a replay playback (full view: both teams).  For every unit of a TRACKED type it
-- writes "[UM]" rows, fine-grained (every PERIOD frames) so a person's micro can be read back:
--   [UM] P f team uid def x z hp vx vz cmd reload | nE dE eDef eV ex ez cx cz | fV nT nRez fx fz     state + the fight around it
--        hp = health fraction; vx vz = velocity (elmos / frame); cmd = current command id (- = none); reload = weapon 1 reloadFrame
--        nE / dE / eDef = enemy armed units within R, the nearest one's distance and type; eV = their metal value; ex ez = the nearest one;
--        cx cz = their metal-weighted centre (-1 when none); fx fz = the same for our armed units within R (tracked ones included)
--        fV = our other armed mobile value within R (tracked units excluded); nT = tracked units of ours within 600; nRez = our rez / con units within 400
--   [UM] C f team uid def cmd x z tgt opts        an order to a tracked unit
--   [UM] R f team uid def tgt cmd                 another unit ordered to repair / guard a tracked unit (rez bots healing it)
--   [UM] H f team uid def dmg adef                damage a tracked unit took in the last PERIOD frames, by attacker type (summed)
--   [UM] K f team uid def x z adef                a tracked unit died
-- `python unit_micro_report.py <infolog.txt>` reads them.
function widget:GetInfo()
    return { name = "MetalBot Unit Micro Log", desc = "replay analysis: fine-grained state of tracked unit types", author = "MetalBot",
             date = "2026", license = "GNU GPL v3", layer = 0, enabled = true }
end

local TRACK = { correap = true, corsumo = true, armbull = true }
local PERIOD = 15
local R = 900
local tracked, armed, helper = {}, {}, {}
local hits = {}        -- uid -> { [adefName] = dmg }

local function Echo(s) Spring.Echo("[UM] " .. s) end

function widget:Initialize()
    for id, d in pairs(UnitDefs) do
        if TRACK[d.name] then tracked[id] = true end
        local mobile = (d.speed or 0) > 0 and not d.isBuilding
        if mobile and d.weapons and #d.weapons > 0 and not d.isBuilder then armed[id] = true end
        if mobile and (d.canResurrect or (d.isBuilder and d.canRepair)) and not d.canFly then helper[id] = true end
        if tracked[id] then
            Echo(string.format("DEF %s range %d hp %d speed %.1f cost %d", d.name, d.maxWeaponRange or 0, d.health or 0, d.speed or 0, d.metalCost or 0))
        end
    end
end

local function Opts(opts)
    if type(opts) ~= "table" then return tostring(opts) end
    local o = (opts.shift and "s" or "") .. (opts.ctrl and "c" or "") .. (opts.alt and "a" or "") .. (opts.right and "r" or "")
    return o ~= "" and o or "-"
end

function widget:UnitCommand(uid, def, team, cmd, params, opts)
    if tracked[def] then
        local x, z, tgt = "-", "-", "-"
        if params then
            if #params >= 3 then x, z = math.floor(params[1]), math.floor(params[3])
            elseif #params == 1 then
                tgt = params[1]
                local tx, _, tz = Spring.GetUnitPosition(params[1])
                if tx then x, z = math.floor(tx), math.floor(tz) end
            end
        end
        Echo(string.format("C %d %d %d %s %d %s %s %s %s", Spring.GetGameFrame(), team, uid, UnitDefs[def].name, cmd, x, z, tostring(tgt), Opts(opts)))
    elseif params and #params == 1 and (cmd == CMD.REPAIR or cmd == CMD.GUARD) then
        local td = Spring.GetUnitDefID(params[1])
        if td and tracked[td] then
            Echo(string.format("R %d %d %d %s %d %d", Spring.GetGameFrame(), team, uid, UnitDefs[def].name, params[1], cmd))
        end
    end
end

function widget:UnitDamaged(uid, def, team, damage, paralyzer, wdef, proj, aid, adef, ateam)
    if not tracked[def] or paralyzer then return end
    local h = hits[uid]
    if not h then h = {}; hits[uid] = h end
    local n = (adef and UnitDefs[adef] and UnitDefs[adef].name) or "?"
    h[n] = (h[n] or 0) + damage
end

function widget:UnitDestroyed(uid, def, team, aid, adef, ateam)
    if not tracked[def] then return end
    local x, _, z = Spring.GetUnitPosition(uid)
    Echo(string.format("K %d %d %d %s %d %d %s", Spring.GetGameFrame(), team, uid, UnitDefs[def].name, x and math.floor(x) or -1, z and math.floor(z) or -1,
        adef and UnitDefs[adef] and UnitDefs[adef].name or "-"))
end

function widget:GameFrame(f)
    if f % PERIOD ~= 0 then return end
    for _, uid in ipairs(Spring.GetAllUnits()) do
        local def = Spring.GetUnitDefID(uid)
        if def and tracked[def] then
            local hp, mhp, _, _, bp = Spring.GetUnitHealth(uid)
            local x, _, z = Spring.GetUnitPosition(uid)
            if x and (bp or 1) >= 1 then
                local team = Spring.GetUnitTeam(uid)
                local ally = Spring.GetUnitAllyTeam(uid)
                local vx, _, vz = Spring.GetUnitVelocity(uid)
                local cmd = Spring.GetUnitCurrentCommand and Spring.GetUnitCurrentCommand(uid)
                local rl = Spring.GetUnitWeaponState(uid, 1, "reloadFrame") or -1
                local nE, dE, eDef, eV, fV, nT, nRez = 0, 1e9, "-", 0, 0, 0, 0
                local ex, ez, cx, cz, fx, fz, fW = -1, -1, 0, 0, 0, 0, 0
                for _, o in ipairs(Spring.GetUnitsInCylinder(x, z, R) or {}) do
                    if o ~= uid then
                        local od = Spring.GetUnitDefID(o)
                        local ox, _, oz = Spring.GetUnitPosition(o)
                        local oa = Spring.GetUnitAllyTeam(o)
                        if od and ox then
                            local d = math.sqrt((ox - x) ^ 2 + (oz - z) ^ 2)
                            if oa ~= ally then
                                if armed[od] then
                                    nE = nE + 1
                                    local w = UnitDefs[od].metalCost or 0
                                    eV = eV + w; cx = cx + w * ox; cz = cz + w * oz
                                    if d < dE then dE, eDef, ex, ez = d, UnitDefs[od].name, ox, oz end
                                end
                            else
                                if armed[od] then local w = UnitDefs[od].metalCost or 0; fW = fW + w; fx = fx + w * ox; fz = fz + w * oz end
                                if tracked[od] then
                                    if d <= 600 then nT = nT + 1 end
                                elseif armed[od] then fV = fV + (UnitDefs[od].metalCost or 0)
                                elseif helper[od] and d <= 400 then nRez = nRez + 1 end
                            end
                        end
                    end
                end
                if eV > 0 then cx, cz = cx / eV, cz / eV else cx, cz = -1, -1 end
                if fW > 0 then fx, fz = fx / fW, fz / fW else fx, fz = -1, -1 end
                Echo(string.format("P %d %d %d %s %d %d %.3f %.2f %.2f %s %d | %d %d %s %d %d %d %d %d | %d %d %d %d %d", f, team, uid, UnitDefs[def].name, x, z,
                    (mhp and mhp > 0) and hp / mhp or 1, vx or 0, vz or 0, tostring(cmd or "-"), rl, nE, nE > 0 and math.floor(dE) or -1, eDef,
                    eV, ex, ez, cx, cz, fV, nT, nRez, fx, fz))
            end
        end
    end
    for uid, h in pairs(hits) do
        local def = Spring.GetUnitDefID(uid)
        for n, d in pairs(h) do
            Echo(string.format("H %d %d %d %s %d %s", f, Spring.GetUnitTeam(uid) or -1, uid, def and UnitDefs[def].name or "?", math.floor(d), n))
        end
    end
    hits = {}
end
