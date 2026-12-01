-- bar_framework/tool_loader.lua
-- Reads tools/*.lua (written by tool_editor.html) and tools/tags.lua.  A TOOL is a set of units + their behaviours + notes: what the
-- goal system (bar_framework/goal_system.lua) picks to hit a region of interest.  Format: tools/README.md.
--
-- USAGE
--   local TL = VFS.Include("LuaUI/Widgets/frozen/CORE_v5_1125/bar_framework/tool_loader.lua")
--   local tools = TL.All()                 -- { [name] = tool }  (names -> defIDs, shares normalised; tools with no known unit dropped)
--   local comp  = TL.Comp(tools.brute_blob, 4000)   -- { corraid = 17 }  (the arena's rounding: floor(budget x share / cost + 0.5))
--   local tags  = TL.Tags()                -- { [name] = { desc, when(F, me), arena } }
--   TL.Refs(tool, "bad_vs")                -- { { kind = "tag"|"tool"|"unit", name, note }, ... }

local M = {}

local DIRS = { "LuaUI/Widgets/frozen/CORE_v5_1125/tools/", "tools/" }

local function Value(defID)
    local d = defID and UnitDefs and UnitDefs[defID]
    return d and ((d.metalCost or 0) + (d.energyCost or 0) / 70) or 0
end
M.Value = Value

local function Include(file)
    for _, dir in ipairs(DIRS) do
        local ok, r = pcall(function() return VFS.Include(dir .. file) end)
        if ok and type(r) == "table" then return r end
    end
    return nil
end

local function ParseRef(r)
    local s = type(r) == "table" and r.ref or r
    if type(s) ~= "string" then return nil end
    local kind, name = s:match("^(%a+):(.+)$")
    if not kind then kind, name = "unit", s end
    return { kind = kind, name = name, note = type(r) == "table" and r.note or nil }
end

-- A raw tool table -> a prepared tool, or nil (no known unit / no share).
function M.Prepare(raw, fallbackName)
    if type(raw) ~= "table" or type(raw.units) ~= "table" then return nil end
    local t = { name = raw.name or fallbackName or "?", desc = raw.desc, control = raw.control,
                targets = {}, budget = { min = 0, max = math.huge }, pros = raw.pros or {}, cons = raw.cons or {},
                good_vs = {}, bad_vs = {}, units = {}, byName = {}, byDef = {} }
    for _, k in ipairs(type(raw.targets) == "table" and raw.targets or {}) do t.targets[k] = true end
    if type(raw.budget) == "table" then
        t.budget.min = tonumber(raw.budget.min) or 0
        t.budget.max = tonumber(raw.budget.max) or math.huge
    end
    for _, side in ipairs({ "good_vs", "bad_vs" }) do
        for _, r in ipairs(type(raw[side]) == "table" and raw[side] or {}) do
            local p = ParseRef(r)
            if p then t[side][#t[side] + 1] = p end
        end
    end
    local sum = 0
    for _, u in ipairs(raw.units) do
        local ud = UnitDefNames and UnitDefNames[u.n]
        if ud and (u.share or 0) > 0 then
            local e = { n = u.n, defID = ud.id, share = u.share, note = u.note, behaviors = u.behaviors, cfg = u.cfg,
                        max = tonumber(u.max), cost = Value(ud.id) }
            t.units[#t.units + 1] = e
            sum = sum + u.share
        end
    end
    if #t.units == 0 or sum <= 0 then return nil end
    for _, u in ipairs(t.units) do
        u.share = u.share / sum
        t.byName[u.n], t.byDef[u.defID] = u, u
    end
    return t
end

function M.Load(name) return M.Prepare(Include(name .. ".lua"), name) end

local cache
-- Every tool in tools/ (tags.lua and README excluded): { [name] = tool }.
function M.All(refresh)
    if cache and not refresh then return cache end
    cache = {}
    local files = {}
    for _, dir in ipairs(DIRS) do
        local ok, list = pcall(VFS.DirList, dir, "*.lua")
        if ok and list and #list > 0 then files = list; break end
    end
    for _, path in ipairs(files) do
        local name = path:match("([^/\\]+)%.lua$")
        if name and name ~= "tags" then
            local t = M.Load(name)
            if t then cache[t.name] = t end
        end
    end
    return cache
end

local tags
function M.Tags(refresh)
    if tags and not refresh then return tags end
    tags = Include("tags.lua") or {}
    return tags
end

function M.Refs(tool, side) return tool and tool[side] or {} end

-- { name = count } for `budget` (metal-equivalent) of this tool: floor(budget x share / cost + 0.5), at least 1 of a unit whose
-- share covers half its cost.  The same rule as combat_arena/referee.lua's Comp for a shares side.
function M.Comp(tool, budget)
    local out = {}
    if not tool or (budget or 0) <= 0 then return out end
    for _, u in ipairs(tool.units) do
        local n = math.floor(budget * u.share / math.max(1, u.cost) + 0.5)
        if u.max then n = math.min(n, u.max) end
        if n >= 1 then out[u.n] = n end
    end
    return out
end

return M
