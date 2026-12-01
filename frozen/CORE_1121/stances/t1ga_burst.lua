-- t1ga_burst (2026-11-26, CORE_T1G_AIR, user: "We are putting some of the value that would go into eco into bombers, that damages our own eco so you
-- want to try and catch up ... reclaim some of the t1 air labs to get them back and put it into eco.  When the last bomber is made you eat a lot of
-- the t1 air labs to invest it into eco"): after the timing attack (machine t1_air: the first big wave has ended) the share drops (share node
-- burst) and the stance has no Whirlwinds, so the spine's plan drops most T1 air plants and reclaims them (slot_spine RECLAIM_UNNEEDED).
-- The ground keeps raiding; a few Valiants keep one air plant.  Shares are of army spend.
local M = {}
M.name = "t1ga_burst"
M.intent = [=[Eco burst after the timing attack: the T1 air plants are reclaimed into eco; Brutes keep raiding.]=]
M.control = [=[click_army raid groups; the fighter screen; no bombing waves.]=]
M.suggestedShare = [=[30]=]
M.plan = { army = "raid", survive = false, support = "unless_raided", raid_groups = 4, batch = true, prod_s = 3 }
M.units = {
  { n = "corraid", share = 0.62, note = [=[Brute]=], behaviors = { "brute_raid" } },
  { n = "corgator", share = 0.14, note = [=[Incisor]=], behaviors = { "gator_raid" } },
  { n = "corveng", share = 0.08, note = [=[Valiant: the screen (keeps one T1 air plant)]=] },
  { n = "corlevlr", share = 0.08, note = [=[Pounder: walls]=], behaviors = { "range_kite" } },
  { n = "corcrash", share = 0.05, note = [=[Trasher: ground AA]=] },
  { n = "corthud", share = 0.03, note = [=[Thug: NEVER built (UNIT_ALLOW) -- the spine's bot lab, for rez bots]=] },
}
M.extras = { { n = "corcrwh", behaviors = { "dragon_raid", "dragon_defend" }, note = [=[Sink Dragons]=] } }
return M
