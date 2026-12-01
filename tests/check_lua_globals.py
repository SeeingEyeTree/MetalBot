"""check_lua_globals.py -- after a refactor, which global names did a Lua file START using?  (A local lost in a split or a move.)

    python tests/check_lua_globals.py                          # every bar_framework/*.lua changed since the submodule's HEAD
    python tests/check_lua_globals.py --rev HEAD~3             # ... since that framework revision
    python tests/check_lua_globals.py --rev a8e2af7 bar_framework/slot_spine.lua

It compiles the old (git show <rev>:<file>, in the bar_framework repo) and the new file with LuaJIT (lupa) and lists the names each one reads
or writes as globals (the GGET / GSET bytecodes, every nested function included).  A NEW global name in a framework module is nearly always a
bug: a local that moved below its first use, a helper deleted while a call stays, a typo.  Engine names (Spring, UnitDefs, WG ...) are fine.
2026-11-30: it found rez_broker's HEALED stat writing globals (M.Init reset them before their `local` lines); tests/check_lua_unbound.py
and a syntax check do not see this.  Exit status 1 when a file has a new global outside ENGINE.
"""
import argparse, os, subprocess, sys
import lupa.luajit21 as L

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FW = os.path.join(ROOT, "bar_framework")
ENGINE = set("Spring VFS UnitDefs UnitDefNames WeaponDefs WeaponDefNames FeatureDefs Game CMD WG Script GL LOG Engine CMDTYPE "
             "widget widgetHandler table string math os io type pairs ipairs next tostring tonumber select unpack pcall error assert "
             "setmetatable getmetatable rawget rawset rawequal setfenv getfenv loadstring require print collectgarbage debug coroutine jit "
             "newproxy xpcall gcinfo _G".split())

_lua = L.LuaRuntime()
_scan = _lua.execute(r'''
local jutil = require("jit.util")
local function find(src)                       -- the GGET / GSET opcodes, from `return foo` and `foo = 1`
    local f = loadstring(src)
    local info = jutil.funcinfo(f)
    for pc = 1, info.bytecodes - 1 do
        local ins = jutil.funcbc(f, pc)
        if jutil.funck(f, -math.floor(ins / 65536) - 1) == "foo" then return ins % 256 end
    end
end
local GGET, GSET = find("return foo"), find("foo = 1")
assert(GGET and GSET and GGET ~= GSET, "GGET / GSET not found")
return function(src, name)
    local f, err = loadstring(src, name)
    if not f then error(err) end
    local out, seen = {}, {}
    local function walk(fn)
        if seen[fn] then return end
        seen[fn] = true
        local info = jutil.funcinfo(fn)
        for pc = 1, info.bytecodes - 1 do
            local ins = jutil.funcbc(fn, pc)
            if not ins then break end
            local op = ins % 256
            if op == GGET or op == GSET then
                local k = jutil.funck(fn, -math.floor(ins / 65536) - 1)
                if type(k) == "string" then out[k] = true end
            end
        end
        local i = 0
        while true do
            local k = jutil.funck(fn, -i - 1)
            if k == nil then break end
            if type(k) == "proto" then walk(k) end
            i = i + 1
        end
    end
    walk(f)
    local list = {}
    for k in pairs(out) do list[#list + 1] = k end
    return table.concat(list, " ")
end
''')


def globals_of(src, name):
    return set(_scan(src, name).split())


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="*", help="bar_framework/... files (default: those changed since --rev)")
    ap.add_argument("--rev", default="HEAD", help="bar_framework revision to compare with (default HEAD)")
    a = ap.parse_args()
    files = a.files
    if not files:
        out = subprocess.run(["git", "-C", FW, "diff", "--name-only", a.rev, "--", "*.lua"], capture_output=True, text=True).stdout.split()
        files = [os.path.join("bar_framework", f) for f in out]
    bad = 0
    for f in files:
        path = os.path.join(ROOT, f)
        if not os.path.exists(path):
            continue
        rel = os.path.relpath(path, FW).replace("\\", "/")
        old = subprocess.run(["git", "-C", FW, "show", f"{a.rev}:{rel}"], capture_output=True, text=True, encoding="utf-8")
        before = globals_of(old.stdout, "old") if old.returncode == 0 else set()
        after = globals_of(open(path, encoding="utf-8").read(), rel)
        new = sorted(after - before - ENGINE)
        if new:
            bad += 1
            print(f"{rel}: NEW globals: {' '.join(new)}")
    print(f"{len(files)} file(s) checked against {a.rev}: " + ("no new globals" if not bad else f"{bad} with new globals"))
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
