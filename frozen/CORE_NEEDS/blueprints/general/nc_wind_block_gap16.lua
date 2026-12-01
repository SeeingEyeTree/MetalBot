-- Blueprint: nc_wind_block_gap16
-- 16-elmo gap between every wind: 64 pitch both ways, 5 x 3 = 15 winds (the mex block's grid).
-- One building-column cell of the nano-column block: 320 wide (x) x 192 tall (z), centred on 0,0.  For viewing in blueprint_editor.html.
-- Grid: 30x30 cells, center at cell (15,15), 1 cell = 16 world units
local M = {}
M.layout = {
    {n="corwin", x= -128, z=  -64, f=0},
    {n="corwin", x=  -64, z=  -64, f=0},
    {n="corwin", x=    0, z=  -64, f=0},
    {n="corwin", x=   64, z=  -64, f=0},
    {n="corwin", x=  128, z=  -64, f=0},
    {n="corwin", x= -128, z=    0, f=0},
    {n="corwin", x=  -64, z=    0, f=0},
    {n="corwin", x=    0, z=    0, f=0},
    {n="corwin", x=   64, z=    0, f=0},
    {n="corwin", x=  128, z=    0, f=0},
    {n="corwin", x= -128, z=   64, f=0},
    {n="corwin", x=  -64, z=   64, f=0},
    {n="corwin", x=    0, z=   64, f=0},
    {n="corwin", x=   64, z=   64, f=0},
    {n="corwin", x=  128, z=   64, f=0},
}
return M
