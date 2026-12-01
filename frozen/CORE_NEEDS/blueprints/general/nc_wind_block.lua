-- Blueprint: nc_wind_block
-- Today's nano-column wind block (layout.lua SPEC.wind): 6 x 4 = 24 winds, 48 pitch, winds touching.
-- One building-column cell of the nano-column block: 320 wide (x) x 192 tall (z), centred on 0,0.  For viewing in blueprint_editor.html.
-- Grid: 30x30 cells, center at cell (15,15), 1 cell = 16 world units
local M = {}
M.layout = {
    {n="corwin", x= -120, z=  -72, f=0},
    {n="corwin", x=  -72, z=  -72, f=0},
    {n="corwin", x=  -24, z=  -72, f=0},
    {n="corwin", x=   24, z=  -72, f=0},
    {n="corwin", x=   72, z=  -72, f=0},
    {n="corwin", x=  120, z=  -72, f=0},
    {n="corwin", x= -120, z=  -24, f=0},
    {n="corwin", x=  -72, z=  -24, f=0},
    {n="corwin", x=  -24, z=  -24, f=0},
    {n="corwin", x=   24, z=  -24, f=0},
    {n="corwin", x=   72, z=  -24, f=0},
    {n="corwin", x=  120, z=  -24, f=0},
    {n="corwin", x= -120, z=   24, f=0},
    {n="corwin", x=  -72, z=   24, f=0},
    {n="corwin", x=  -24, z=   24, f=0},
    {n="corwin", x=   24, z=   24, f=0},
    {n="corwin", x=   72, z=   24, f=0},
    {n="corwin", x=  120, z=   24, f=0},
    {n="corwin", x= -120, z=   72, f=0},
    {n="corwin", x=  -72, z=   72, f=0},
    {n="corwin", x=  -24, z=   72, f=0},
    {n="corwin", x=   24, z=   72, f=0},
    {n="corwin", x=   72, z=   72, f=0},
    {n="corwin", x=  120, z=   72, f=0},
}
return M
