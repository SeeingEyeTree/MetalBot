-- bar_framework/spine_grid.lua
-- The FORWARD SPINE's lattice (user 2026-11-23, blueprints/general/Demonstrative.lua): pure geometry, no Spring calls, so the spine
-- (slot_spine.lua GRID), the arena's pathing test (combat_arena/path_out.lua) and the Lua tests share one model.
--
-- LOCAL FRAME: u runs along the spine's axis (toward the enemy: the way every lab faces), v across it.  World = origin + u*(dx,dz) + v*(px,pz).
--
--   BLOCK (i, j)  = a T1 lab (96) at the centre + 4 nanos (48) at (+-72, +-72): a 192 square.  i = row along u (0 = nearest the base),
--                   j = column across v (0 .. COLS-1).  Block centres are PITCH (336) apart, so the lanes between blocks are 144 wide
--                   = one T2 lab.
--   LANE  (i, j)  = the side lane between columns j and j+1 in row i (runs along u): a T2 lab's spot (kind "t2").  A T2 swap reclaims the two
--                   T1 labs beside it and builds one T2 lab here; their 8 nanos all reach it.
--   CROSS (i, j)  = the crossing of the lanes between rows i, i+1 and columns j, j+1: a gantry's spot (kind "t3", 192).  It overlaps the
--                   4 inner corner nanos of its quad by 24, so they are reclaimed first.
--   DOOR RULE     = a lab's door faces +u.  The cross lane in front of a standing lab is never built on (the exit); every placement must
--                   also pass DoorPathsOK: a BFS on a 24-elmo grid (footprints grown by the unit's clearance) from the cell in front of
--                   each door to the outside of the lattice's bounding box.
--   FILL          = at higher tech (a T2 / T3 lab in the quad), a block whose T1 lab is gone becomes a 4x4 square of nanos (16), and a side
--                   lane with no lab gets 2 columns of nanos at its edges (8 per row), like the blueprint's top-right quad.
--
-- API:  G.New{ox, oz, dx, dz, px, pz, cols, pitch}    G.ToWorld(g, u, v)    G.BlockUV / LaneUV / CrossUV (g, i, j)
--       G.Items(g, state) -> list of footprints { n, u, v, half, lab, kind, key }       (state: see G.Items)
--       G.DoorPaths(items, opts) -> ok, results{ [key] = true/false }                     G.Dump(g, items) -> blueprint layout (world-relative)

local G = {}

G.CFG = {
    PITCH    = 336,      -- block centre to block centre (192 block + 144 lane)
    NANO_OFF = 72,       -- corner nano offset from the block centre
    COLS     = 2,        -- blocks across the axis (2: every block has an open outer flank)
    CELL     = 24,       -- BFS grid (every footprint edge here is a multiple of 24)
    MARGIN   = 192,      -- BFS area beyond the bounding box
    CLEAR    = { t1 = 24, t2 = 32, t3 = 56 },   -- half-width a lab's units need (grow every footprint by this): Pounder 32 / Tzar 64 / Behemoth 112
    T1_LAB   = "corvp", T2_LAB = "coravp", T3_LAB = "corgant", NANO = "cornanotc",
    AIR      = { corap = true, coraap = true },   -- air labs: their units fly, so their own doors need no path (user 2026-11-23); they still block others
    HALF     = { cornanotc = 24, corvp = 48, corlab = 48, corap = 72, coravp = 72, coralab = 72, coraap = 72, corgant = 96 },
}

local floor, abs = math.floor, math.abs

function G.New(o)
    local K = G.CFG
    local g = {
        ox = o.ox or 0, oz = o.oz or 0,
        dx = o.dx or 0, dz = o.dz or 1,
        cols = o.cols or K.COLS, pitch = o.pitch or K.PITCH,
    }
    g.px = o.px or g.dz            -- default across axis: the front turned 90 degrees
    g.pz = o.pz or -g.dx
    if g.px == 0 and g.pz == 0 then g.px, g.pz = 1, 0 end
    return g
end

function G.ToWorld(g, u, v) return g.ox + g.dx * u + g.px * v, g.oz + g.dz * u + g.pz * v end
-- world -> local (the axes are unit vectors and orthogonal)
function G.ToLocal(g, x, z)
    local rx, rz = x - g.ox, z - g.oz
    return rx * g.dx + rz * g.dz, rx * g.px + rz * g.pz
end

local function ColV(g, j) return (j - (g.cols - 1) / 2) * g.pitch end
function G.BlockUV(g, i, j) return i * g.pitch, ColV(g, j) end
function G.LaneUV(g, i, j)  return i * g.pitch, ColV(g, j + 0.5) end
function G.CrossUV(g, i, j) return (i + 0.5) * g.pitch, ColV(g, j + 0.5) end

function G.Half(name) return G.CFG.HALF[name] or 48 end
function G.Tier(name)
    local h = G.Half(name)
    if name == G.CFG.NANO then return nil end
    if h >= 96 then return "t3" elseif h >= 72 then return "t2" end
    return "t1"
end

-- Footprints for a lattice state:
--   state.blocks[i][j] = { lab = "corvp" | false, nanos = "corner" | "fill" | false }      (missing block = nothing there)
--   state.lanes[i][j]  = "coravp" (a lab) | "fill" | nil
--   state.cross[i][j]  = "corgant" | nil
-- Returns a list of { n, u, v, half, lab = bool, kind = "block"|"lane"|"cross"|"fill", key }.  A gantry at a crossing drops the 4 inner corner
-- nanos of its quad (they overlap it); a lane lab drops nothing (the T2 swap removes the two T1 labs beside it: the caller sets lab = false).
function G.Items(g, state)
    local K, out = G.CFG, {}
    local function add(n, u, v, kind, key) out[#out + 1] = { n = n, u = u, v = v, half = G.Half(n), lab = n ~= K.NANO, kind = kind, key = key } end
    local inner = {}            -- [i..":"..j..":"..su..":"..sv] = true: corner nanos a gantry removed
    for i, row in pairs(state.cross or {}) do
        for j, lab in pairs(row) do
            if lab then
                inner[i .. ":" .. j .. ":1:1"] = true; inner[i .. ":" .. (j + 1) .. ":1:-1"] = true
                inner[(i + 1) .. ":" .. j .. ":-1:1"] = true; inner[(i + 1) .. ":" .. (j + 1) .. ":-1:-1"] = true
            end
        end
    end
    for i, row in pairs(state.blocks or {}) do
        for j, b in pairs(row) do
            local bu, bv = G.BlockUV(g, i, j)
            if b.lab then add(b.lab, bu, bv, "block", "b" .. i .. ":" .. j) end
            if b.nanos == "corner" or (b.nanos == "fill" and b.lab) then
                for _, su in ipairs({ -1, 1 }) do
                    for _, sv in ipairs({ -1, 1 }) do
                        if not inner[i .. ":" .. j .. ":" .. su .. ":" .. sv] then
                            add(K.NANO, bu + su * K.NANO_OFF, bv + sv * K.NANO_OFF, "block", "n" .. i .. ":" .. j .. ":" .. su .. ":" .. sv)
                        end
                    end
                end
            elseif b.nanos == "fill" then           -- no lab: the whole 192 square as 4x4 nanos (minus any a gantry needs)
                for a = 0, 3 do
                    for c = 0, 3 do
                        local du, dv = -72 + 48 * a, -72 + 48 * c
                        local su, sv = du > 0 and 1 or -1, dv > 0 and 1 or -1
                        local corner = abs(du) == 72 and abs(dv) == 72
                        if not (corner and inner[i .. ":" .. j .. ":" .. su .. ":" .. sv]) then
                            add(K.NANO, bu + du, bv + dv, "fill", "f" .. i .. ":" .. j .. ":" .. a .. ":" .. c)
                        end
                    end
                end
            end
        end
    end
    -- a gantry at CROSS (i, j) exits into LANE (i+1, j): that lane is its door and is never filled; fill nanos never touch a gantry either
    local gantryAt, doorLane = {}, {}
    for i, row in pairs(state.cross or {}) do
        for j, lab in pairs(row) do
            if lab then
                local cu, cv = G.CrossUV(g, i, j)
                gantryAt[#gantryAt + 1] = { u = cu, v = cv, half = G.Half(lab) }
                doorLane[(i + 1) .. ":" .. j] = true
            end
        end
    end
    for i, row in pairs(state.lanes or {}) do
        for j, what in pairs(row) do
            local lu, lv = G.LaneUV(g, i, j)
            -- 3 columns of nanos fill the lane's 144 solid, 4 along u.  (2 columns at the edges left a 48 sliver a Pounder fits into, which
            -- led nowhere: the engine's path test, combat_arena/path_out.lua 2026-11-23, had rear-row units wander into it for 40-60 s.)
            if what == "fill" and not doorLane[i .. ":" .. j] then
                for a = 0, 3 do
                    for _, side in ipairs({ -1, 0, 1 }) do
                        local it = { u = lu - 72 + 48 * a, v = lv + side * 48, half = 24 }
                        local hit = false
                        for _, gt in ipairs(gantryAt) do if G.Overlaps(it, gt) then hit = true; break end end
                        if not hit then add(K.NANO, it.u, it.v, "fill", "l" .. i .. ":" .. j .. ":" .. a .. ":" .. side) end
                    end
                end
            elseif what == "fill" then
                -- (the gantry's door lane: left open)
            elseif what then
                add(what, lu, lv, "lane", "L" .. i .. ":" .. j)
            end
        end
    end
    for i, row in pairs(state.cross or {}) do
        for j, lab in pairs(row) do
            if lab then local cu, cv = G.CrossUV(g, i, j); add(lab, cu, cv, "cross", "X" .. i .. ":" .. j) end
        end
    end
    return out
end

-- Do two footprints overlap (squares, local frame)?
function G.Overlaps(a, b)
    return abs(a.u - b.u) < a.half + b.half and abs(a.v - b.v) < a.half + b.half
end

-- DOOR PATHS: for every lab in `items`, can a unit of its tier's clearance get from the cell in front of its door (+u) to outside the
-- bounding box?  opts.clear overrides the clearance per tier.  Returns allOK, { [item.key] = true/false }.
function G.DoorPaths(items, opts)
    opts = opts or {}
    local K = G.CFG
    local C = K.CELL
    if #items == 0 then return true, {} end
    local u0, u1, v0, v1 = 1e18, -1e18, 1e18, -1e18
    for _, it in ipairs(items) do
        u0, u1 = math.min(u0, it.u - it.half), math.max(u1, it.u + it.half)
        v0, v1 = math.min(v0, it.v - it.half), math.max(v1, it.v + it.half)
    end
    u0, u1, v0, v1 = u0 - K.MARGIN, u1 + K.MARGIN, v0 - K.MARGIN, v1 + K.MARGIN
    local nu, nv = floor((u1 - u0) / C) + 1, floor((v1 - v0) / C) + 1
    local results, allOK = {}, true
    local grids = {}
    local function Grid(clear)
        if grids[clear] then return grids[clear] end
        local blocked = {}
        for _, it in ipairs(items) do
            local h = it.half + clear
            local a0, a1 = floor((it.u - h - u0) / C), floor((it.u + h - u0) / C)
            local b0, b1 = floor((it.v - h - v0) / C), floor((it.v + h - v0) / C)
            for a = math.max(0, a0), math.min(nu - 1, a1) do
                local cu = u0 + (a + 0.5) * C
                if abs(cu - it.u) < h then
                    for b = math.max(0, b0), math.min(nv - 1, b1) do
                        local cv = v0 + (b + 0.5) * C
                        if abs(cv - it.v) < h then blocked[a * nv + b] = true end
                    end
                end
            end
        end
        grids[clear] = blocked
        return blocked
    end
    for _, lab in ipairs(items) do
        if lab.lab and not K.AIR[lab.n] then
            local tier = G.Tier(lab.n) or "t1"
            local clear = (opts.clear and opts.clear[tier]) or K.CLEAR[tier] or 24
            local blocked = Grid(clear)
            -- start: the cells just past the door (front edge + clearance), across the door's middle 48
            local su = lab.u + lab.half + clear + C / 2
            local a = floor((su - u0) / C)
            local queue, seen, head = {}, {}, 1
            for dv = -24, 24, C do
                local b = floor((lab.v + dv - v0) / C)
                local id = a * nv + b
                if a >= 0 and a < nu and b >= 0 and b < nv and not blocked[id] and not seen[id] then seen[id] = true; queue[#queue + 1] = id end
            end
            local ok = false
            while head <= #queue do
                local id = queue[head]; head = head + 1
                local ca, cb = floor(id / nv), id % nv
                if ca == 0 or cb == 0 or ca == nu - 1 or cb == nv - 1 then ok = true; break end
                -- (a border cell ends the search above, so an inner cell's 4 neighbours never wrap)
                local nb = { id - nv, id + nv, id - 1, id + 1 }
                for k = 1, 4 do
                    local n = nb[k]
                    if not seen[n] and not blocked[n] then seen[n] = true; queue[#queue + 1] = n end
                end
            end
            results[lab.key] = ok
            if not ok then allOK = false end
        end
    end
    return allOK, results
end

-- Every pair of items that overlaps (a bad layout); [] for a good one.
function G.Clashes(items)
    local out = {}
    for a = 1, #items do
        for b = a + 1, #items do
            if G.Overlaps(items[a], items[b]) then out[#out + 1] = { items[a].key, items[b].key } end
        end
    end
    return out
end

-- Items -> blueprint-style layout in WORLD offsets from the origin ({n, x, z, f}), f = the labs' facing for the grid's axis.
function G.Dump(g, items)
    local f
    if g.dz > 0 then f = 0 elseif g.dz < 0 then f = 2 elseif g.dx > 0 then f = 1 else f = 3 end
    local out = {}
    for _, it in ipairs(items) do
        local x, z = G.ToWorld(g, it.u, it.v)
        out[#out + 1] = { n = it.n, x = x - g.ox, z = z - g.oz, f = f, key = it.key, lab = it.lab }
    end
    return out
end

return G
