-- t1ga_mix (2026-11-26, CORE_T1G_AIR, user: "slowly swaps over to [medium tanks] that still try and raid"): t1g_raid's plan, Incisors and
-- Brutes half and half (machine t1_air: from 180 m/s; t1ga_prep then goes mostly Brutes).  Shares are of army spend.
local M = {}
M.name = "t1ga_mix"
M.intent = [=[Raid with Incisors and Brutes, half and half: the slow swap to medium tanks.]=]
M.control = [=[click_army raid groups (as t1g_raid).]=]
M.suggestedShare = [=[60]=]
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 5, batch = true, prod_s = 3 }
M.units = {
  { n = "corgator", share = 0.44, note = [=[Incisor]=], behaviors = { "gator_raid" } },
  { n = "corraid", share = 0.43, note = [=[Brute]=], behaviors = { "brute_raid" } },
  { n = "corthud", share = 0.04, note = [=[Thug: NEVER built (UNIT_ALLOW) -- the share only makes the spine plan a bot lab, for rez bots]=] },
  { n = "corlevlr", share = 0.03, note = [=[Pounder: heavy_push squads]=], behaviors = { "range_kite" } },
  { n = "corveng", share = 0.03, note = [=[Valiant]=] },
  { n = "corshad", share = 0.03, note = [=[Whirlwind: keeps the air lab]=] },
}
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons]=] } }
return M
