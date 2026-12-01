-- Blueprint: nc_wind_block_rowgap16
-- 16-elmo gap between rows only: 6 across touching (48 pitch), 3 rows at 64 pitch = 18 winds.
-- One building-column cell of the nano-column block: 320 wide (x) x 192 tall (z), centred on 0,0.  For viewing in blueprint_editor.html.
-- Grid: 30x30 cells, center at cell (15,15), 1 cell = 16 world units
local M = {}
M.layout = {
    {n="corwin", x= -120, z=  -64, f=0},
    {n="corwin", x=  -72, z=  -64, f=0},
    {n="corwin", x=  -24, z=  -64, f=0},
    {n="corwin", x=   24, z=  -64, f=0},
    {n="corwin", x=   72, z=  -64, f=0},
    {n="corwin", x=  120, z=  -64, f=0},
    {n="corwin", x= -120, z=    0, f=0},
    {n="corwin", x=  -72, z=    0, f=0},
    {n="corwin", x=  -24, z=    0, f=0},
    {n="corwin", x=   24, z=    0, f=0},
    {n="corwin", x=   72, z=    0, f=0},
    {n="corwin", x=  120, z=    0, f=0},
    {n="corwin", x= -120, z=   64, f=0},
    {n="corwin", x=  -72, z=   64, f=0},
    {n="corwin", x=  -24, z=   64, f=0},
    {n="corwin", x=   24, z=   64, f=0},
    {n="corwin", x=   72, z=   64, f=0},
    {n="corwin", x=  120, z=   64, f=0},
}
return M
