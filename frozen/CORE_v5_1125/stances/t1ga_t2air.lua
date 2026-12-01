-- t1ga_t2air (2026-11-26, CORE_T1G_AIR, user: "After an eco burst you make t2 air and go for a t2 bombing run.  It is the next step.  The first
-- bombing run is a timing attack.  You go t2 air for wasps and t2 figs"): Hailstorm waves (bomb_run: 75 s bank, scouted -> go, all fighters, radar
-- planes ahead), Wasps, Nighthawks.  plan.air_prep: the nano columns build T2 air labs (in the reserved spots, NC_LAB_RESERVE) and their nanos for
-- the comp (NC_AIR_PREP); plan.air_allin: those block labs build the stance's air (lab_rules BLOCK_AIR_STANCE); the spine may plant coraap too.
local M = {}
M.name = "t1ga_t2air"
M.intent = [=[T2 air: Hailstorm waves with Nighthawks and radar planes, Wasps against raids; Brutes hold the front.]=]
M.control = [=[bomb_run (75 s bank, scouted -> go, all fighters); fighter_screen; Wasps to area_defence's air squad.]=]
M.suggestedShare = [=[80]=]
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 4, batch = true, prod_s = 3, bomb_bank = true, air_prep = true, air_allin = true }
M.units = {
  { n = "corhurc", share = 0.38, note = [=[Hailstorm: the T2 waves]=] },
  { n = "corvamp", share = 0.16, note = [=[Nighthawk: screen, then escort]=] },
  { n = "corape", share = 0.14, note = [=[Wasp: answers raids]=] },
  { n = "corawac", share = 0.03, note = [=[radar plane: ahead of the waves]=] },
  { n = "corraid", share = 0.19, note = [=[Brute]=], behaviors = { "brute_raid" } },
  { n = "corlevlr", share = 0.06, note = [=[Pounder: walls]=], behaviors = { "range_kite" } },
  { n = "corthud", share = 0.02, note = [=[Thug: NEVER built (UNIT_ALLOW) -- the spine's bot lab, for rez bots]=] },
}
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons]=] } }
return M
