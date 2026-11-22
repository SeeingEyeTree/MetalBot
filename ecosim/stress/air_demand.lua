-- ecosim/stress/air_demand.lua (2026-11-22, KPF 27; user: "Force a signal where it would build more figs and check that it can build more figs
-- and labs to scale up"): from FROM_FRAME the labs see AIR_VALUE of remembered enemy air (WG.MetalBot.intel.airValue: the fighter target is
-- AA_VALUE_RATIO x it, capped by FIGHTER_MAX) and an enemy air raid near our groups (raidAir: the aa elements, AIR_PRESSURE_FIGHTERS).
-- Every minute: [AIRDEMAND] fighters standing, T2 air labs, metal income.
--   python eco_sim.py run --bot candidates/CORE_v4 --patch ecosim/stress/air_demand.lua --tag air_demand --seeds 1-4
local FROM_FRAME = tonumber(os.getenv("AIRDEMAND_FROM") or "") or 12 * 60 * 30
local AIR_VALUE = tonumber(os.getenv("AIRDEMAND_VALUE") or "") or 8000
local S = WG.Strategy
if not S then error("air_demand: no WG.Strategy") end
local orig = S.Tick
local FIGHTERS = { corveng = true, corvamp = true }
S.Tick = function(self, frame, state)
    local mb = WG.MetalBot
    if mb and frame >= FROM_FRAME then
        mb.intel = mb.intel or {}
        mb.intel.airValue = math.max(mb.intel.airValue or 0, AIR_VALUE)
        mb.raidAir = { active = true, near = AIR_VALUE, lastF = frame, checkF = frame }
    end
    if frame % 1800 < 30 then
        local f, labs, labsWip = 0, 0, 0
        for _, uid in ipairs(Spring.GetTeamUnits(Spring.GetMyTeamID()) or {}) do
            local d = UnitDefs[Spring.GetUnitDefID(uid) or -1]
            if d and FIGHTERS[d.name] and not Spring.GetUnitIsBeingBuilt(uid) then f = f + 1 end
            if d and d.name == "coraap" then
                if Spring.GetUnitIsBeingBuilt(uid) then labsWip = labsWip + 1 else labs = labs + 1 end
            end
        end
        local _, _, _, mi = Spring.GetTeamResources(Spring.GetMyTeamID(), "metal")
        Spring.Echo(string.format("[AIRDEMAND] %d:%02d fighters %d, T2 air labs %d (+%d building), metal income %.0f%s", math.floor(frame / 1800),
            math.floor(frame / 30) % 60, f, labs, labsWip, mi or 0, frame >= FROM_FRAME and " (air demand ON)" or ""))
    end
    return orig(self, frame, state)
end
