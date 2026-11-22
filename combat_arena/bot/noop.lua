-- combat_arena/bot/noop.lua -- the "bot" of both teams in an arena run (combat_arena.py).  It does nothing: the arena
-- referee (combat_arena/referee.lua, loaded unshimmed with the host's full view) spawns and orders every unit.
function widget:GetInfo()
    return { name = "Arena Noop", desc = "placeholder bot for combat_arena.py", layer = 0, enabled = true }
end
