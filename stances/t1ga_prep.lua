-- t1ga_prep (2026-11-26, CORE_T1G_AIR): Brutes raid (more of the army in Brutes, "more of a focus on raiding") while the nano columns build the
-- air base: plan.air_prep turns on NC_AIR_PREP (T2 air labs + fed nanos for the air comp, energy target >= its E_RATIO).  Machine t1_air
-- leaves it for t1ga_air once the air build power and the energy can take most of the income (air_spend_frac / air_e_cover).
local M = {}
M.name = "t1ga_prep"
M.intent = [=[Brutes raid while the nano columns build T2 air labs, nanos round them and energy for the air all-in.]=]
M.control = [=[click_army raid groups (as t1g_raid).]=]
M.suggestedShare = [=[50]=]
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 5, batch = true, prod_s = 3, air_prep = true }
M.units = {
  { n = "corhurc", share = 0.06, note = [=[Hailstorm: a small share so the spine plans its T2 air plants (lanes, fed nanos) before the all-in; under SMALL_SHARE, built only while under it]=] },
  { n = "corraid", share = 0.68, note = [=[Brute]=], behaviors = { "brute_raid" } },
  { n = "corgator", share = 0.12, note = [=[Incisor]=], behaviors = { "gator_raid" } },
  { n = "corthud", share = 0.04, note = [=[Thug: NEVER built (UNIT_ALLOW) -- the spine's bot lab, for rez bots]=] },
  { n = "corlevlr", share = 0.03, note = [=[Pounder: heavy_push squads]=], behaviors = { "range_kite" } },
  { n = "corveng", share = 0.04, note = [=[Valiant: the first fighters of the screen]=] },
  { n = "corshad", share = 0.03, note = [=[Whirlwind: keeps the air lab]=] },
}
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons]=] } }
return M
