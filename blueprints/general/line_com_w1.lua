-- Blueprint: line_com_w1  (2026-11-27, opener study from the slimegirl G4 replay: "1 wind, lab, cons on repeat, no nanos")
-- line_com's frame and spots, but only 1 wind + the bot lab: the commander then goes to its lane of the line, the cons to theirs.
-- No starter nano: con #1 takes lane 2 at once (macro_runtime StarterHasNano).
local M = {}
M.layout = {
    {n="corwin", x=  -56, z=  -72, f=0},
    {n="corlab", x=   64, z=   64, f=0},
}
return M
