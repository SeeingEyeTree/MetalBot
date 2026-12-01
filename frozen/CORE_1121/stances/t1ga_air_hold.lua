-- t1ga_air_hold (2026-11-26, CORE_T1G_AIR game 2: the all-in at 9% Brutes lost 475k of static and the commander to Incisor / Brute raids while the
-- bombers killed 223k): the air all-in while home is not covered (machine t1_air: goal posture fortify) -- the air keeps building, but 40% of
-- the spend goes to Brutes and Pounders until the goal system says home is covered again.  Shares are of army spend.
local M = {}
M.name = "t1ga_air_hold"
M.intent = [=[Air all-in with the front held: Hailstorms keep coming, Brutes and Pounders take 40% until home is covered.]=]
M.control = [=[as t1ga_air; Pounders to area_defence's walls.]=]
M.suggestedShare = [=[95]=]
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 3, batch = true, prod_s = 3, air_prep = true, air_allin = true }
M.units = {
  { n = "corhurc", share = 0.45, note = [=[Hailstorm]=] },
  { n = "corvamp", share = 0.12, note = [=[Nighthawk]=] },
  { n = "corawac", share = 0.03, note = [=[radar plane]=] },
  { n = "corraid", share = 0.22, note = [=[Brute]=], behaviors = { "brute_raid" } },
  { n = "corlevlr", share = 0.16, note = [=[Pounder: the walls]=], behaviors = { "range_kite" } },
  { n = "corthud", share = 0.02, note = [=[Thug: NEVER built (UNIT_ALLOW) -- keeps the spine's bot lab, for rez bots]=] },
}
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons]=] } }
return M
