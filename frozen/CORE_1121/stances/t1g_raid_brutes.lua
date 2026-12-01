-- t1g_raid_brutes (2026-11-23, CORE_T1G: T1 units only -- Incisors, Brutes, Pounders, Valiants, Shurikens, Whirlwinds; machines/t1_goals.lua maps the goal system's
-- posture to this stance; knowledge/sessions/t1_goals_2026-11-23.md).  Shares are of army SPEND (metal + E/70): Incisor 135.7, Brute 269.3, Pounder 257.1,
-- Valiant 113, Whirlwind 215.7.  Every stance keeps a little air so the spine keeps its T1 air lab (no lab churn when the posture flips); the
-- Shurikens and most fighters come from the lab rules' floors (ShuriWant / FighterWant), the bombers fly by the goal's bomb plan (bomb_run).

local M = {}
M.name = "t1g_raid_brutes"
M.intent = [=[Raid with Brutes (income >= 250), Pounder walls.]=]
M.control = [=[click_army raid groups (3, survive, batches).]=]
M.suggestedShare = [=[60]=]
-- (survive off, user 2026-11-23: "units that are attacking should always commit to the dive ... error on the side of being too aggressive")
-- (2026-11-24, from the user's game vs DRAGON_ECO: squads of 6-11 working several parts of the base at once -> 5 raid groups, launch at 3 s of
--  production, was 3 groups / 8 s)
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 5, batch = true, prod_s = 3 }
-- (2026-11-24, user: "make a tweak def ... t1 cor vp to build Blitz ... see if it can get the same kind of results": armflash replaces corgator; needs METALBOT_TWEAKDEFS=tweakdefs/corvp_blitz.lua)
-- (2026-11-24 later, user: "time to go back to testing with gators ... gators need a bit more methodical approach": corgator again; for Blitz put
--  armflash back here and in the lab VCHEAP_UNIT, and run with METALBOT_TWEAKDEFS=tweakdefs/corvp_blitz.lua)
-- (shares 2026-11-23 after game 8, user: "pounders are being over built ... just try and defend with gators": Pounders only in fortify; was, after game 4: fewer Pounders standing in walls and fewer fighters, more of the army in the raid)
-- (2026-11-24 Blitz test: Blitz are the main raider all game, Brutes the heavier part)
M.units = {
  { n = "corraid", share = 0.34, note = [=[Brute]=], behaviors = { "brute_raid" } },
  { n = "corgator", share = 0.53, note = [=[Incisor]=], behaviors = { "gator_raid" } },
  { n = "corthud", share = 0.04, note = [=[Thug: NEVER built (UNIT_ALLOW) -- the share only makes the spine plan a bot lab, for rez bots (user 2026-11-25: pure Pounders for the heavy group)]=] },
  { n = "corlevlr", share = 0.03, note = [=[Pounder: heavy_push squads (the lab's PUSH want adds more as the spine nears the enemy)]=], behaviors = { "range_kite" } },
  { n = "corveng", share = 0.03, note = [=[Valiant]=] },
  { n = "corshad", share = 0.03, note = [=[Whirlwind]=] },
}
-- v5 (2026-11-25): the metal sink's Dragons (CORE_v5 SINK; CORE_T1G never builds them) raid in waves and help defend while they wait
-- (unit_runtime gives a sink Dragon the stance's extras; with none they stood idle at the sink all game)
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons: waves of 50 (commander, build power, AA, eco); the waiting ones help defend]=] } }
return M
