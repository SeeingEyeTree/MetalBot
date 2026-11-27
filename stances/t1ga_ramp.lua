-- t1ga_ramp (2026-11-26, CORE_T1G_AIR v2, user: "using t1 bombers instead of t2 might be better ... T1 air labs also let you make shurikens that
-- can help defend raids ... give bombers a ramping function of the metal that would go to eco.  A ramp works better ... would still allow the
-- ground army to do its job.  Doing it as one big swap would turn the game into a commander or base race"): Brutes keep raiding on what the
-- army share bought when the stance began; the share machine eases the share up (t1_air: ramp node) and every point of it above that goes to
-- Whirlwinds (plan.bomber_ramp, strategy.lua) -- but first Valiants, until the labs' fighter target is met (user 2026-11-26: "no point in making
-- bombers if they will just die to fighters").  The spine plans T1 air plants for them as they grow.  plan.bomb_bank: bomb_run's 75 s bank and
-- scouted launch.  Shares are of army spend; the Whirlwind share is the ramp's floor.
local M = {}
M.name = "t1ga_ramp"
M.intent = [=[Brutes raid as before; the metal the eco would get ramps into Whirlwinds, banked (landed, behind the base) at most 75 s.]=]
M.control = [=[click_army raid groups; bomb_run (75 s bank, scouted -> go, all fighters escort); fighter_screen; Shurikens to area_defence.]=]
M.suggestedShare = [=[70]=]
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 5, batch = true, prod_s = 3, bomb_bank = true,
           bomber_ramp = { unit = "corshad", base = 0.6, min = 0.08, max = 0.75, fighter = "corveng", fighter_min = 0.35, gate = "air_open" } }   -- fighters first: until the air is open (the goal system: enemy fighters small, or ours >= 1.5x theirs) the ramp buys Valiants (>= 35% of army spend) and no Whirlwinds
M.units = {
  { n = "corshad", share = 0.08, note = [=[Whirlwind: the ramp's unit (its share grows with the army share)]=] },
  { n = "corraid", share = 0.60, note = [=[Brute]=], behaviors = { "brute_raid" } },
  { n = "corgator", share = 0.12, note = [=[Incisor]=], behaviors = { "gator_raid" } },
  { n = "corveng", share = 0.05, note = [=[Valiant: the fighter screen, then the escort]=] },
  { n = "corbw", share = 0.06, note = [=[Shuriken: answers raids (area_defence's air squad)]=] },
  { n = "corthud", share = 0.03, note = [=[Thug: NEVER built (UNIT_ALLOW) -- the spine's bot lab, for rez bots]=] },
  { n = "corlevlr", share = 0.03, note = [=[Pounder: heavy_push / walls]=], behaviors = { "range_kite" } },
  { n = "corfink", share = 0.03, note = [=[Fink: the waves' scouts]=] },
}
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons]=] } }
return M
