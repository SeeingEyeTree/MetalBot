-- t1ga_air (2026-11-26, CORE_T1G_AIR, user: "as close to 100% army spend as possible on mostly t2 air and just enough medium tanks for the front to
-- not completely collapse ... just make bombers and figs"): the air all-in.  plan.air_allin: the nano columns' T2 air labs build the stance's
-- air units (lab_rules BLOCK_AIR_STANCE); bomb_run banks the Hailstorms at most 75 s (BANK_MAX_S) and sends every fighter with the wave, 2 radar
-- planes ahead (WAVE_SCOUT_NAMES).  The ground shares are under lab_rules' SMALL_SHARE (0.10): the spine's T1 labs build them only while they are
-- under their share, so they never take the air's budget.  Shares are of army spend.
local M = {}
M.name = "t1ga_air"
M.intent = [=[Air all-in: Hailstorm waves with every fighter and 2 radar planes at the eco / commander, past the AA; a few Brutes hold the front.]=]
M.control = [=[bomb_run (75 s bank, all fighters escort, opportunistic drops); fighter_screen round the base while the bombers bank; ground as raid groups.]=]
M.suggestedShare = [=[95]=]
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 3, batch = true, prod_s = 3, air_prep = true, air_allin = true }
M.units = {
  { n = "corhurc", share = 0.68, note = [=[Hailstorm: the bombers]=] },
  { n = "corvamp", share = 0.15, note = [=[Nighthawk: the fighter screen, then the escort]=] },
  { n = "corawac", share = 0.03, note = [=[radar plane: 2 fly ahead of each wave]=] },
  { n = "corraid", share = 0.09, note = [=[Brute: holds the front]=], behaviors = { "brute_raid" } },
  { n = "corthud", share = 0.02, note = [=[Thug: NEVER built (UNIT_ALLOW) -- keeps the spine's bot lab, for rez bots]=] },
  { n = "corlevlr", share = 0.03, note = [=[Pounder: heavy_push / walls]=], behaviors = { "range_kite" } },
}
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons]=] } }
return M
