-- T1 push (user 2026-10-28): two fast raid groups of Brutes and one slow group of Pounders that walk toward the enemy base together,
-- with Lashers kiting behind.  The raid groups steer round enemy force (SURVIVE), fight toward the enemy base and only step back to kite;
-- they do not return to defend (reinforcements do).  Batches: new units gather at the stage and join the weakest group together.
local M = {}
M.name = "t1_push"
M.intent = [=[T1 push: Brutes in two raid groups hit enemy build power and eco; Pounders walk as the slow third group; Lashers cover and kite.]=]
M.control = [=[click_army: 2 fast raid groups + 1 slow group (units slower than 50), SURVIVE steering, batch reinforcement; no recall on an attack (raid_response + held-home production defend).]=]
M.suggestedShare = [=[55]=]
M.plan = { army = "raid", survive = true, support = "unless_raided", raid_groups = 2, slow_group = true, batch = true, prod_s = 12 }
M.units = {
  { n = "corraid", share = 0.6000, ratio = 0.5700, perK = 2.200, cost = 269.3, note = [=[Brute: the raid groups]=], behaviors = { "brute_raid" } },
  { n = "corlevlr", share = 0.3000, ratio = 0.3100, perK = 1.200, cost = 257.1, note = [=[Pounder: the slow group]=] },
  { n = "cormist", share = 0.1000, ratio = 0.1200, perK = 0.528, cost = 189.3, note = [=[Lasher: AA escort, kites at range]=], behaviors = { "range_kite" } },
}
M.extras = {
  { n = "corgator", behaviors = { "gator_raid" }, note = [=[Incisors left over from the opening]=] },
}
return M
