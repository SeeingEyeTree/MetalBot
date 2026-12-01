-- t1_goals (2026-11-23, CORE_T1G: "try and beat the saved version of CORE ... with just gators, brutes, fighters, shurikens and pounders"):
-- the goal system (bar_framework/goal_system.lua, unit_runtime GOALS = { ACT = true }) picks the POSTURE; this machine only maps it to a stance
-- (signal goal_posture) and never leaves T1 (no t2_raid / late nodes).  Notes: knowledge/sessions/t1_goals_2026-11-23.md.
--
-- STANCE MACHINE
--   raid / raid_brutes   the default (Incisors, Brutes from 250 m/s), Pounder walls
--   fortify              the units we have cannot cover a ground threat: Pounders first (they fill the walls farthest from the labs)
--   bomb                 the air is open and a target is in reach: Whirlwinds + Valiants (the goal sizes the wave and says go)
--   mass                 one ground army saved up at the stage, launched together on one target
-- SHARE MACHINE: v4_demons's opening (0 to 4:00, 0.6, 0.75 spam to 9:00), then 0.55; 0.75 while the goal builds toward a bomb wave / mass army;
-- no eco / defended bursts (T1G aggression, after game 4; their nodes are gone too -- unreachable nodes get the machine REJECTED: games 6-11
-- ran on the fallback share 0.2 because of that); ATTACK is 0.8, not 1.0 (G4: the share sat at attack for most of 7:00-19:00 and the eco starved).
return {
  name = "t1_goals", version = 1,

  stance_machine = {
    initial = "raid",
    nodes = {
      raid        = { stance = "t1g_raid",        x = 60,  y = 260 },
      raid_brutes = { stance = "t1g_raid_brutes", x = 310, y = 260 },
      fortify     = { stance = "t1g_fortify",     x = 560, y = 100 },
      bomb        = { stance = "t1g_bomb",        x = 560, y = 260 },
      mass        = { stance = "t1g_mass",        x = 560, y = 420 },
    },
    edges = {
      { from = "raid", to = "raid_brutes", prio = 10, hold_s = 5, note = "income >= 250 m/s: Brutes instead of Incisors",
        when = { sig = "metal_income", op = ">=", val = 250 } },
    },
    any_edges = {
      { to = "fortify", prio = 100, note = "goal: home is not covered",
        when = { sig = "goal_posture", op = "==", val = "fortify" } },
      { to = "bomb", prio = 90, hold_s = 3, note = "goal: the air is open, bomb",
        when = { sig = "goal_posture", op = "==", val = "bomb" } },
      { to = "mass", prio = 80, hold_s = 3, note = "goal: mass one army on one target",
        when = { sig = "goal_posture", op = "==", val = "mass" } },
      { to = "raid_brutes", prio = 71, hold_s = 3, note = "goal: raid (Brutes)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = ">=", val = 250 } } } },
      { to = "raid", prio = 70, hold_s = 3, note = "goal: raid (Incisors)",
        when = { all = { { sig = "goal_posture", op = "==", val = "raid" }, { sig = "metal_income", op = "<", val = 250 } } } },
    },
  },

  share_machine = {
    initial = "open",
    nodes = {
      open      = { share = 0.0,  ramp_s = 1,  x = 60,   y = 100 },
      start     = { share = 0.6,  ramp_s = 5,  x = 60,   y = 260 },
      spam      = { share = 0.75, ramp_s = 5,  x = 300,  y = 260 },
      main      = { share = 0.7,  ramp_s = 10, x = 560,  y = 260 },   -- (0.55 in game 4: we out-earned CORE_1121 1.7x and still built less army)
      build     = { share = 0.8,  ramp_s = 10, x = 810,  y = 100 },   -- the goal is saving up for a bomb wave / mass army
      attack    = { share = 0.8,  ramp_s = 3,  x = 1060, y = 420 },
    },
    edges = {
      { from = "open", to = "start", prio = 30, note = "4:00: the army starts spending",
        when = { sig = "minute", op = ">=", val = 4 } },
      { from = "start", to = "spam", prio = 15, hold_s = 10, note = "income >= 126 m/s: all the spine's nanos on",
        when = { sig = "metal_income", op = ">=", val = 126 } },
      { from = "start", to = "main", prio = 9, note = "9:00",
        when = { sig = "minute", op = ">=", val = 9 } },
      { from = "spam", to = "main", prio = 9, hold_s = 5, note = "9:00: only the opening spams",
        when = { sig = "minute", op = ">=", val = 9 } },
      { from = "spam", to = "main", prio = 8, hold_s = 20, note = "income fell under 111 m/s",
        when = { sig = "metal_income", op = "<", val = 111 } },
      { from = "main", to = "build", prio = 18, hold_s = 5, note = "the goal saves up for a bomb wave / a mass army",
        when = { all = { { any = { { sig = "goal_posture", op = "==", val = "bomb" }, { sig = "goal_posture", op = "==", val = "mass" } } },
                         { ["not"] = { sig = "goal_ready" } } } } },
      { from = "build", to = "main", prio = 18, hold_s = 5, note = "the wave / army is ready, or the goal changed",
        when = { any = { { sig = "goal_ready" }, { all = { { sig = "goal_posture", op = "!=", val = "bomb" }, { sig = "goal_posture", op = "!=", val = "mass" } } } } } },
      -- (T1G aggression, game 4: no eco / defended bursts)  { from = "main", to = "eco_burst", prio = 15, hold_s = 5, note = "the fighting is all on the far side: a burst of eco",
      -- (T1G aggression, game 4: no eco / defended bursts)  when = { all = { { sig = "minute", op = ">=", val = 10 }, { sig = "home_quiet_s", op = ">=", val = 45 },
      -- (T1G aggression, game 4: no eco / defended bursts)  { sig = "share_age_s", op = ">=", val = 90 }, { ["not"] = { sig = "bad_trade" } } } } },
      -- (T1G aggression, game 4: no eco / defended bursts)  { from = "eco_burst", to = "main", prio = 20, note = "an enemy on our side",
      -- (T1G aggression, game 4: no eco / defended bursts)  when = { sig = "home_quiet_s", op = "<", val = 5 } },
      -- (T1G aggression, game 4: no eco / defended bursts)  { from = "eco_burst", to = "main", prio = 10, note = "the burst is over",
      -- (T1G aggression, game 4: no eco / defended bursts)  when = { sig = "share_age_s", op = ">=", val = 90 } },
      -- (T1G aggression, game 4: no eco / defended bursts)  { from = "main", to = "def_burst", prio = 16, note = "the units we have cover the raid: sneak out some eco",
      -- (T1G aggression, game 4: no eco / defended bursts)  when = { all = { { sig = "minute", op = ">=", val = 8 }, { sig = "def_threats", op = ">=", val = 1 },
      -- (T1G aggression, game 4: no eco / defended bursts)  { sig = "def_cover_s", op = ">=", val = 15 }, { sig = "share_age_s", op = ">=", val = 60 } } } },
      -- (T1G aggression, game 4: no eco / defended bursts)  { from = "attack", to = "def_burst", prio = 25, note = "the attack is covered by the units we have",
      -- (T1G aggression, game 4: no eco / defended bursts)  when = { all = { { sig = "minute", op = ">=", val = 8 }, { sig = "def_threats", op = ">=", val = 1 },
      -- (T1G aggression, game 4: no eco / defended bursts)  { sig = "def_cover_s", op = ">=", val = 15 }, { sig = "share_age_s", op = ">=", val = 20 } } } },
      -- (T1G aggression, game 4: no eco / defended bursts)  { from = "def_burst", to = "main", prio = 20, note = "the defence needs units",
      -- (T1G aggression, game 4: no eco / defended bursts)  when = { sig = "def_need_units" } },
      -- (T1G aggression, game 4: no eco / defended bursts)  { from = "def_burst", to = "main", prio = 10, note = "the defended burst is over",
      -- (T1G aggression, game 4: no eco / defended bursts)  when = { sig = "share_age_s", op = ">=", val = 20 } },
      { from = "attack", to = "main", prio = 20, hold_s = 20, note = "the attack is over",
        when = { all = { { ["not"] = { sig = "under_attack" } }, { sig = "enemy_near_base", op = "<", val = 300 }, { sig = "minute", op = ">=", val = 9 } } } },
      { from = "attack", to = "start", prio = 19, hold_s = 20, note = "the attack is over (before 9:00)",
        when = { all = { { ["not"] = { sig = "under_attack" } }, { sig = "enemy_near_base", op = "<", val = 300 } } } },
    },
    any_edges = {
      { to = "attack", prio = 50, note = "a real attack the built defence does not cover",
        when = { all = { { sig = "minute", op = ">=", val = 4 }, { any = { { sig = "under_attack" }, { sig = "enemy_near_base", op = ">=", val = 600 } } },
                         { ["not"] = { sig = "def_covered" } } } } },
    },
  },
}
