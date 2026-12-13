-- ecosim/runner.lua -- run a bot folder's real widgets against the simulated engine.  Driven by eco_sim.py:
--   result_json = dofile("ecosim/runner.lua")(args)
-- args: root (repo path with trailing slash), bot (folder, repo-relative), widgets (file names), vacuum (bool),
--       end_frame, seed, phys {KEY=value}, set {module={KEY=value}}, presets {module={add={..}, remove={..}}},
--       patch (Lua file run after the widgets load), snap_every (frames between unit-position snapshots)

return function(args)
    local root = args.root
    local P = dofile(root .. "ecosim/physics.lua")
    for k, v in pairs(args.phys or {}) do
        local sub = type(k) == "string" and k:match("^SINK%.(.+)$")      -- --phys SINK.hold=10 sets one field
        if sub then P.SINK[sub] = v else P[k] = v end
    end
    if args.sink then P.SINK.on = true end
    P.SEED = args.seed or 1
    math.randomseed(args.seed or 1)
    -- DETERMINISTIC ITERATION (2026-12-13).  LuaJIT seeds its string hash from OS randomness per Lua state, and hashes table /
    -- function keys by address (ASLR, and the allocator's randomised mmap hints), so `pairs` visits string- and object-keyed
    -- tables in a different order in every process.  Any loop that keeps "the first / best" with a tie, or acts in visit order,
    -- then makes a different choice, and the run diverges: the same bot + seed gave income at 20:00 of 1709-2483.  Numbers and
    -- booleans hash by value, so a table whose keys are all numbers / booleans already iterates the same way in every run (given
    -- the same history): it is passed through untouched (fast).  Any other table's keys are sorted (numbers < strings <
    -- booleans < the rest).  Table / function keys have no order of their own: they are ranked by when `pairs` first met them,
    -- numbered in the engine's walk order, so a table that gains several new object keys between two walks is NOT guaranteed
    -- repeatable (none occur in CORE_v5: ECOSIM_PAIRS_STATS shows the sites if a run ever stops repeating).  ECOSIM_NONDETERMINISTIC=1 turns it off (the engine's own order, for comparison); ECOSIM_PAIRS_STATS=1 prints how
    -- many pairs() calls took which path and where object keys were met.
    -- JIT OFF (2026-12-13).  LuaJIT's trace compiler made ~1 run in 7 part from the rest: its hot counters are slots hashed by bytecode
    -- ADDRESS, so where traces start differs per process, and compiled code does not always give the interpreter's floating-point bits.  A
    -- tie the bot breaks with `<` (flak trucks: 4 planes parked on one spot, the "nearest" chosen by the last bit of a distance) then went
    -- the other way.  40 of 40 runs were identical with the JIT off, and a 20-min game ran in 29 s instead of 42 (the bot's code is branchy
    -- and many short loops: traces were mostly overhead).  ECOSIM_JIT=1 turns it back on.
    local function EnvOn(name) local v = os.getenv and os.getenv(name); return v ~= nil and v ~= "" and v ~= "0" end
    if jit and not EnvOn("ECOSIM_JIT") then jit.off(); jit.flush() end
    if not EnvOn("ECOSIM_NONDETERMINISTIC") then
        local rawpairs, rawnext, type, sort = pairs, next, type, table.sort
        local RANK = { number = 1, string = 2, boolean = 3 }
        local seq, nseq = setmetatable({}, { __mode = "k" }), 0      -- object key -> first-seen number
        local stats = EnvOn("ECOSIM_PAIRS_STATS") and { fast = 0, sorted = 0, objects = 0, sites = {}, calls = {} } or nil
        -- ECOSIM_PAIRS_SHUFFLE=<n>: a different but repeatable order (sorted, then shuffled by a private generator seeded with n;
        -- math.random is not touched).  ECOSIM_PAIRS_SHUFFLE_SITE=<file:line>[,...] limits it to pairs() calls made at those
        -- lines.  Used to find which loops' choices depend on visit order (knowledge/eco_sim.md, "Order-sensitive choices").
        local shuffleSeed = os.getenv and tonumber(os.getenv("ECOSIM_PAIRS_SHUFFLE") or "")
        local shuffleSites
        if shuffleSeed and os.getenv("ECOSIM_PAIRS_SHUFFLE_SITE") then
            shuffleSites = {}
            for site in string.gmatch(os.getenv("ECOSIM_PAIRS_SHUFFLE_SITE"), "[^,]+") do shuffleSites[site] = true end
        end
        local rs = (shuffleSeed or 1) * 2654435761 % 2147483647
        if rs == 0 then rs = 1 end
        local function srand(n)                       -- Park-Miller, private to the shuffle
            rs = rs * 16807 % 2147483647
            return 1 + rs % n
        end
        local function CallSite()
            local info = debug.getinfo(3, "Sl")
            return info and (info.short_src .. ":" .. (info.currentline or 0)) or "?"
        end
        local function less(a, b)
            local ta, tb = type(a), type(b)
            if ta ~= tb then return (RANK[ta] or 9) < (RANK[tb] or 9) end
            if ta == "number" or ta == "string" then return a < b end
            if ta == "boolean" then return (not a) and b end
            return seq[a] < seq[b]
        end
        local function iter(keys)
            local i, t = 0, keys.t
            return function()
                i = i + 1
                local k = keys[i]
                if k == nil then return nil end
                return k, t[k]
            end
        end
        pairs = function(t)
            local mt = getmetatable(t)
            if mt and mt.__pairs then return rawpairs(t) end
            local keys, n, kind = nil, 0, 0           -- kind: 0 numbers / booleans only, 1 + strings, 2 + objects
            for k in rawnext, t do
                local tk = type(k)
                if tk == "string" then
                    if kind < 1 then kind = 1 end
                elseif tk ~= "number" and tk ~= "boolean" then
                    kind = 2
                end
                n = n + 1
            end
            if kind == 0 then
                if stats then stats.fast = stats.fast + 1 end
                return rawnext, t, nil
            end
            keys = { t = t }
            local objs
            n = 0
            for k in rawnext, t do
                n = n + 1; keys[n] = k
                local tk = type(k)
                if tk ~= "number" and tk ~= "string" and tk ~= "boolean" and not seq[k] then
                    objs = objs or {}; objs[#objs + 1] = k
                end
            end
            if objs then
                -- unseen object keys get the next numbers in the order this walk met them (repeatable only if one is new per walk)
                for _, k in ipairs(objs) do nseq = nseq + 1; seq[k] = nseq end
                if stats then
                    stats.objects = stats.objects + 1
                    local info = debug.getinfo(2, "Sl")
                    local site = info and (info.short_src .. ":" .. (info.currentline or 0)) or "?"
                    stats.sites[site] = (stats.sites[site] or 0) + #objs
                end
            end
            if stats then
                stats.sorted = stats.sorted + 1
                if n > 1 then local site = CallSite(); stats.calls[site] = (stats.calls[site] or 0) + 1 end
            end
            if kind == 1 then
                local allStr = true
                for i = 1, n do if type(keys[i]) ~= "string" then allStr = false; break end end
                if allStr then sort(keys) else sort(keys, less) end
            else
                sort(keys, less)
            end
            if shuffleSeed and n > 1 and (not shuffleSites or shuffleSites[CallSite()]) then
                for i = n, 2, -1 do local j = srand(i); keys[i], keys[j] = keys[j], keys[i] end
            end
            return iter(keys)
        end
        if stats then
            ECOSIM_PAIRS_STATS_REPORT = function()
                local rows = {}
                for site, n in rawpairs(stats.sites) do rows[#rows + 1] = { site, n } end
                sort(rows, function(a, b) return a[2] > b[2] end)
                local out = { string.format("[PAIRS] fast %d, sorted %d, with new object keys %d", stats.fast, stats.sorted, stats.objects) }
                for i = 1, math.min(25, #rows) do out[#out + 1] = string.format("[PAIRS]   %6d object keys first met at %s", rows[i][2], rows[i][1]) end
                local crow = {}
                for site, n in rawpairs(stats.calls) do crow[#crow + 1] = { site, n } end
                sort(crow, function(a, b) return a[2] > b[2] end)
                for i = 1, #crow do out[#out + 1] = string.format("[PAIRS-SITE] %d %s", crow[i][2], crow[i][1]) end
                return table.concat(out, "\n")
            end
        end
    end

    local W = dofile(root .. "ecosim/world.lua")
    local D = dofile(root .. "ecosim/unitdefs.lua")
    local defsById, defsByName = {}, {}
    for _, d in pairs(D.units) do defsById[d.id] = d; defsByName[d.name] = d end
    W.Init(P, defsById)
    W.defsByName = defsByName
    if args.trace then W.trace = {}; for _, id in ipairs(args.trace) do W.trace[id] = true end end
    local CMD_FIGHT = W.CMD.FIGHT

    -- ── config overrides: wrap every bot_config instance ────────────────────
    local setOv = args.set or {}
    local presetOv = args.presets or {}
    SIM_MACRO_OVERRIDES = setOv.macro        -- macro_runtime.Install merges these over the bot's own options (--set macro.KEY=value)
    local applied = {}
    local function Wrap(BC)
        if type(BC) ~= "table" or BC._simWrapped then return BC end
        BC._simWrapped = true
        local origApply, origPreset = BC.Apply, BC.Preset
        BC.Preset = function(module, ...)
            local po = presetOv[module]
            if not po then return origPreset(module, ...) end
            local list = {}
            local drop = {}
            for _, n in ipairs(po.remove or {}) do drop[n] = true end
            for i = 1, select("#", ...) do
                local a = select(i, ...)
                if not (type(a) == "string" and drop[a]) then list[#list + 1] = a end
            end
            -- added groups go before the bot's own table (last arg) so the bot's closures stay
            local last = list[#list]
            if type(last) == "table" then list[#list] = nil end
            for _, n in ipairs(po.add or {}) do list[#list + 1] = n end
            if type(last) == "table" then list[#list + 1] = last end
            Spring.Echo(string.format("[SIM] preset %s: +%s -%s", module, table.concat(po.add or {}, ","),
                table.concat(po.remove or {}, ",")))
            return origPreset(module, unpack(list))
        end
        BC.Apply = function(module, defaults, overrides, label, nilOptions)
            local ov = setOv[module]
            if ov then
                local m = {}
                for k, v in pairs(overrides or {}) do m[k] = v end
                for k, v in pairs(ov) do m[k] = v end
                overrides = m
                applied[module] = true
                local parts = {}
                for k, v in pairs(ov) do parts[#parts + 1] = k .. "=" .. tostring(v) end
                table.sort(parts)
                Spring.Echo(string.format("[SIM] override %s: %s", module, table.concat(parts, " ")))
            end
            return origApply(module, defaults, overrides, label, nilOptions)
        end
        return BC
    end
    local modules = {}       -- rel path -> module tables (for overrides never passed through BC.Apply)
    local function IncludeHook(rel, r)
        if rel:find("bar_framework/bot_config%.lua$") then return Wrap(r) end
        local name = rel:match("bar_framework/([%w_]+)%.lua$")
        if name and type(r) == "table" and type(r.CFG) == "table" then
            modules[name] = modules[name] or {}
            table.insert(modules[name], r)
        end
        return r
    end

    local API = dofile(root .. "ecosim/spring_api.lua")
    API.Install(W, P, defsById, defsByName, D.weapons or {}, root, { includeHook = IncludeHook })

    -- ── widgets ─────────────────────────────────────────────────────────────
    local widgets = {}
    local errors = {}
    local prof = { callin = 0, step = 0, orders = 0 }
    widgetHandler = {
        RemoveWidget = function(self, w) end, RemoveCallIn = function() end, UpdateCallIn = function() end,
        RegisterGlobal = function() end, DeregisterGlobal = function() end, IsWidgetKnown = function() return false end,
    }
    local function ReadFile(p)
        local f = assert(io.open(p, "r"))
        local s = f:read("*a")
        f:close()
        return s
    end
    local snippet = args.vacuum and ReadFile(root .. "ecosim/vac_snippet.lua") or nil   -- (was runs_stance/, untracked in 448c754: the default vacuum run crashed)
    for _, name in ipairs(args.widgets) do
        local path = root .. args.bot .. "/" .. name
        local src = ReadFile(path)
        if snippet and name == "lab_controller.lua" then src = src .. "\n" .. snippet end
        local chunk, err = loadstring(src, "@" .. args.bot .. "/" .. name)
        if not chunk then error("load " .. name .. ": " .. tostring(err)) end
        local w = { _name = name }
        local env = setmetatable({ widget = w, widgetHandler = widgetHandler }, { __index = _G })
        setfenv(chunk, env)
        local ok, e = pcall(chunk)
        if not ok then
            errors[#errors + 1] = { frame = 0, widget = name, err = tostring(e) }
            W.Log("[SIM-ERR] " .. name .. " load: " .. tostring(e))
        else
            widgets[#widgets + 1] = w
        end
    end

    local tb = debug.traceback
    local function CallW(w, name, ...)
        local f = w[name]
        if not f or w._removed then return end
        local ok, e = xpcall(function(...) return f(w, ...) end, tb, ...)
        if not ok then
            errors[#errors + 1] = { frame = W.frame, widget = w._name, callin = name, err = tostring(e) }
            W.Log("[SIM-ERR] " .. w._name .. " " .. name .. ": " .. tostring(e))
            w._removed = true          -- BAR removes a widget whose callin errors
            W.Log("[SIM-ERR] widget removed: " .. w._name)
        end
    end

    -- stock widget emulation: unit_immobile_builder (nano turrets: FIGHT when created and when idle)
    local function NanoFight(id, defID, team)
        if not P.NANO_FIGHT or team ~= W.myTeam then return end
        local d = defsById[defID]
        if not (d and d.isBuilder and not d.canMove and not d.isFactory) then return end
        local u = W.units[id]
        if not u then return end
        local x = u.x > P.MAP_X / 2 and u.x - 50 or u.x + 50
        local z = u.z > P.MAP_Z / 2 and u.z - 50 or u.z + 50
        W.GiveOrderAny(id, CMD_FIGHT, { x, P.GROUND_Y, z }, { "meta" })
    end

    W.callin = function(name, ...)
        local t0 = os.clock()
        if name == "UnitCreated" or name == "UnitIdle" then
            local id, defID, team = ...
            NanoFight(id, defID, team)
        end
        local team = select(3, ...)
        for i = 1, #widgets do CallW(widgets[i], name, ...) end
        prof.callin = prof.callin + os.clock() - t0
    end

    for i = 1, #widgets do CallW(widgets[i], "Initialize") end
    -- --set for a module that never went through BC.Apply (it reads M.CFG at use time, e.g. army_groups): written into its CFG table
    for m, ov in pairs(setOv) do
        if not applied[m] and modules[m] then
            local parts = {}
            for _, r in ipairs(modules[m]) do for k, v in pairs(ov) do r.CFG[k] = v end end
            for k, v in pairs(ov) do parts[#parts + 1] = k .. "=" .. tostring(v) end
            table.sort(parts)
            applied[m] = true
            W.Log("[SIM] override " .. m .. ".CFG: " .. table.concat(parts, " "))
        end
    end
    if args.patch then
        local ok, e = pcall(dofile, args.patch)
        if not ok then errors[#errors + 1] = { frame = 0, widget = "patch", err = tostring(e) } end
    end
    for i = 1, #widgets do CallW(widgets[i], "GameStart") end

    -- ── sampling ────────────────────────────────────────────────────────────
    local timeline, snaps = {}, {}
    local function CountUnits(team)
        local fin, wip = {}, {}
        for _, id in ipairs(W.TeamList(team)) do
            local u = W.units[id]
            if u then
                local tgt = u.built and fin or wip
                tgt[u.cat] = (tgt[u.cat] or 0) + 1
            end
        end
        return fin, wip
    end
    local function CopyLedger(l)
        local o = {}
        for cls, t in pairs(l) do o[cls] = {}; for k, v in pairs(t) do o[cls][k] = math.floor(v + 0.5) end end
        return o
    end
    local function Sample(frame)
        local T = W.teams[W.myTeam]
        local fin, wip = CountUnits(W.myTeam)
        local bp = 0
        for _, id in ipairs(W.TeamList(W.myTeam)) do
            local u = W.units[id]
            if u and u.built and u.isBuilder then bp = bp + (u.d.buildSpeed or 0) end
        end
        timeline[#timeline + 1] = {
            frame = frame, m = T.metal, ms = T.mStor, mi = T.mInc, mx = T.mExp, mp = T.mPull,
            e = T.energy, es = T.eStor, ei = T.eInc, ex = T.eExp, ep = T.ePull,
            mprod = T.mProduced, eprod = T.eProduced, mused = T.mUsed, mwaste = T.mWaste, ewaste = T.eWaste,
            mrecl = T.mReclaimed, units = T.count, fin = fin, wip = wip, bp = bp, mexfrac = T.mexFrac,
            ledger = CopyLedger(T.ledger), spent = CopyLedger({ x = T.spentBy }).x,
            stallM = T.stallM, stallE = T.stallE, blocked = T.blockedBuilds or 0,
            sink_blocks = T.sink and #T.sink.blocks or 0, dragon_m = T.sink and T.sink.unitM_spent or 0,
            dragons = T.sink and T.sink.unitsDone or 0, sink_setup_m = T.sink and T.sink.setupM_spent or 0,
        }
    end
    local function Snap(frame)
        local list = {}
        for _, id in ipairs(W.TeamList(W.myTeam)) do
            local u = W.units[id]
            if u then list[#list + 1] = { u.d.name, math.floor(u.x), math.floor(u.z), math.floor(u.progress * 100) / 100 } end
        end
        snaps[#snaps + 1] = { frame = frame, units = list }
    end

    -- ── main loop ───────────────────────────────────────────────────────────
    local END = args.end_frame or 36000
    local stateDump = os.getenv and os.getenv("ECOSIM_STATE_DUMP") and io.open(os.getenv("ECOSIM_STATE_DUMP"), "w")
    local STEP = P.STEP
    local snapEvery = args.snap_every or 1800
    local wall0 = os.clock()
    local minuteWall = {}
    W.frame = 0
    for frame = 1, END do
        W.frame = frame
        if frame == 1 then
            W.Spawn("corcom", 0, P.START[1][1], P.START[1][2])
            W.Spawn("corcom", 1, P.START[2][1], P.START[2][2])
        end
        local t0 = os.clock()
        W.ApplyOrders(frame)
        prof.orders = prof.orders + os.clock() - t0
        if frame % STEP == 0 then
            local t1 = os.clock()
            W.Step(STEP)
            prof.step = prof.step + os.clock() - t1
        end
        W.callin("GameFrame", frame)
        if frame % P.SAMPLE_EVERY == 0 then Sample(frame) end
        if frame % snapEvery == 0 then Snap(frame) end
        if stateDump and frame % 30 == 0 then
            -- ECOSIM_STATE_DUMP=<file>: one line per second of every unit's id / position / build state / hp, to find where two runs part
            local ids = {}
            for id in pairs(W.units) do ids[#ids + 1] = id end
            table.sort(ids)
            local parts = { tostring(frame) }
            for _, id in ipairs(ids) do
                local u = W.units[id]
                parts[#parts + 1] = string.format("%d:%.3f,%.3f,%.4f,%.2f", id, u.x or 0, u.z or 0, u.progress or 1, u.hp or u.health or 0)
            end
            stateDump:write(table.concat(parts, " "), "\n")
        end
        if frame % 1800 == 0 then minuteWall[#minuteWall + 1] = os.clock() - wall0 end
        if #errors > 20 then break end
    end
    if stateDump then stateDump:close() end

    -- overrides for modules that never went through BC.Apply: report them (they were not applied)
    local notApplied = {}
    for m in pairs(setOv) do if not applied[m] then notApplied[#notApplied + 1] = m end end

    local missing = {}
    for k in pairs(W.missing) do missing[#missing + 1] = k end
    table.sort(missing)
    local log = {}
    for i, l in ipairs(W.log) do log[i] = { l[1], l[2] } end

    local result = {
        args = { bot = args.bot, seed = args.seed, end_frame = END, vacuum = args.vacuum, set = setOv, presets = presetOv,
                 phys = args.phys or {} },
        timeline = timeline, snaps = snaps, events = W.events, log = log, errors = errors, missing = missing,
        overrides_not_applied = notApplied, blocked_by = W.teams[W.myTeam].blockedBy or {},
        prof = { wall = os.clock() - wall0, callin = prof.callin, step = prof.step, orders = prof.orders,
                 minute_wall = minuteWall, orders_given = W.ordersGiven or 0, scans = Spring and Spring.__scans },
    }
    if ECOSIM_PAIRS_STATS_REPORT then io.stderr:write(ECOSIM_PAIRS_STATS_REPORT() .. "\n") end
    return result
end
