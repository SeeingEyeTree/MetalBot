-- tests/engine/spy_radius_fixture/spy_radius_test.lua -- engine measurement of the spy bot's self-destruct EMP (run by tests/engine/spy_radius_test.py;
-- user 2026-11-23: "give a spy bot and units at different distances to see what gets stunned").  Loaded for both teams by single_client.py; only
-- team 0 acts (the host has cheats on).  Two rings, each round one of our spies (corspy, team 0): units (also team 0) at DISTS elmos, one per
-- distance, spread round the circle -- ring A Grunts (corak, light), ring B Brutes (corraid, heavier: shows the damage falling with distance).
-- At BLOW_F both spies self-destruct; CHECK_F later every unit's distance, stunned (GetUnitIsStunned), paralyse damage / max hp and hp are logged:
--   [SR] spy <ring> at (x, z): countdown seen <s>        [SR] <ring> <name> d=<dist> stunned=<bool> para=<para/mhp> hp=<hp/mhp>   [SR] DONE
function widget:GetInfo()
    return { name = "Spy Radius Test", desc = "spy self-destruct EMP radius", layer = 0, enabled = true }
end

local TEAM, FOE = 0, 0     -- all ours: the EMP hits friend and foe alike, and enemy units would shoot the uncloaked spy / be hidden by fog
local SPAWN_F, BLOW_F = 90, 300
local DISTS = { 100, 140, 180, 220, 260, 300, 340, 380, 420, 460, 500, 540 }
local RINGS = {
    { key = "A", unit = "corak",   x = 3000, z = 3000 },
    { key = "B", unit = "corraid", x = 5000, z = 3000 },
}
local mine = Spring.GetMyTeamID() == TEAM
local spies, placed, blownF, checked = {}, {}, nil, false

local function Echo(fmt, ...) Spring.Echo(string.format("[SR] " .. fmt, ...)) end
local function Give(name, team, x, z)
    Spring.SendCommands(string.format("give 1 %s %d @%d,%d,%d", name, team, x, Spring.GetGroundHeight(x, z) or 0, z))
end

function widget:GameFrame(f)
    if not mine then return end
    if f == SPAWN_F then
        for _, r in ipairs(RINGS) do
            Give("corspy", TEAM, r.x, r.z)
            for i, d in ipairs(DISTS) do
                local a = (i - 1) * (2 * math.pi / #DISTS)
                Give(r.unit, FOE, r.x + math.cos(a) * d, r.z + math.sin(a) * d)
            end
        end
        Echo("spawn orders sent")
    elseif f == BLOW_F then
        for _, r in ipairs(RINGS) do
            for _, uid in ipairs(Spring.GetTeamUnits(TEAM) or {}) do
                local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                local x, _, z = Spring.GetUnitPosition(uid)
                if d and d.name == "corspy" and x and (x - r.x) ^ 2 + (z - r.z) ^ 2 < 150 * 150 then
                    spies[r.key] = { uid = uid, x = x, z = z }
                    Spring.GiveOrderToUnit(uid, CMD.STOP, {}, {})
                    Spring.GiveOrderToUnit(uid, 65, {}, {})          -- CMD.SELFD
                    Echo("spy %s (%d) at (%d, %d) self-destructs; def selfDCountdown %s", r.key, uid, x, z, tostring(d.selfDCountdown))
                end
            end
        end
        blownF = f
    elseif blownF and not checked then
        -- the moment both spies are gone, wait 10 frames and read every unit
        local alive = 0
        for _, s in pairs(spies) do
            if Spring.GetUnitDefID(s.uid) then alive = alive + 1 elseif not s.goneF then s.goneF = f; Echo("spy gone after %.2f s", (f - blownF) / 30) end
        end
        if (alive == 0 and f >= (math.max(spies.A and spies.A.goneF or 0, spies.B and spies.B.goneF or 0)) + 10) or f >= blownF + 30 * 30 then
            checked = true
            for _, r in ipairs(RINGS) do
                local s = spies[r.key]
                local cx, cz = s and s.x or r.x, s and s.z or r.z
                local rows = {}
                for _, uid in ipairs(Spring.GetAllUnits() or {}) do
                    local ud = UnitDefs[Spring.GetUnitDefID(uid) or -1]
                    if Spring.GetUnitTeam(uid) == FOE and ud and ud.name == r.unit then
                        local x, _, z = Spring.GetUnitPosition(uid)
                        local dd = x and math.sqrt((x - cx) ^ 2 + (z - cz) ^ 2)
                        if dd and dd < 800 then
                            local _, stunned = Spring.GetUnitIsStunned(uid)
                            local hp, mhp, para = Spring.GetUnitHealth(uid)
                            rows[#rows + 1] = { d = dd, s = string.format("%s %s d=%d stunned=%s para=%.2f hp=%.2f", r.key, r.unit, dd, tostring(stunned),
                                (para or 0) / math.max(mhp or 1, 1), (hp or 0) / math.max(mhp or 1, 1)) }
                        end
                    end
                end
                table.sort(rows, function(a, b) return a.d < b.d end)
                for _, row in ipairs(rows) do Echo("%s", row.s) end
            end
            Echo("DONE")
        end
    end
end
