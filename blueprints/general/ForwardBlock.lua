-- Blueprint: ForwardBlock (the forward spine's block, user 2026-11-23; see blueprints/general/Demonstrative.lua and bar_framework/spine_grid.lua)
-- A T1 lab (96) in the slot at the centre + 4 nanos at its corners: a 192 square.  +x is the front (the way the lab faces); the spine's lattice
-- puts blocks 336 apart, so the lanes between them are 144 = one T2 lab.  The lab itself is not in the layout: slot_spine places it in the slot.
local M = {}
M.layout = {
    { n = "cornanotc", x =  72, z = -72, f = 0 },    -- (front corners first: nearest the lab's door, where its units come out)
    { n = "cornanotc", x =  72, z =  72, f = 0 },
    { n = "cornanotc", x = -72, z = -72, f = 0 },
    { n = "cornanotc", x = -72, z =  72, f = 0 },
}
M.slots = { { x = 0, z = 0 } }
return M
