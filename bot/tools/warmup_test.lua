-- Run from the repository root with Lua 5.4.
package.path = "bot/modules/?.lua;" .. package.path
local forbidden = 0
local function reject()
    forbidden = forbidden + 1
    error("unexpected input or write")
end
joypad = {set = reject}
local frame = 42
emu = {
    framecount = function() return frame end,
    frameadvance = function() frame = frame + 1 end,
}
local version, reads = 0, 0
memory = {
    writebyte = reject, write_u8 = reject, write_bytes_as_array = reject,
    getmemorydomainlist = function() return {"CartRAM"} end,
    readbyte = function() reads = reads + 1 return 0 end,
    hash_region = function(addr)
        return tostring(addr == 0x2D10 and version or 0)
    end,
}
local now = 0
os.clock = function() return now end
local wall = 0
local elapsed = setmetatable({}, {__index = function() return wall end})
luanet = {load_assembly = function() end, import_type = function()
    return {StartNew = function() return {Elapsed = elapsed} end}
end}
local Budget = require("data.frame_budget")
Budget.now = reject
local Warmup = require("data.warmup")
local Collection = require("data.collection")
local state = {read8 = function() return 0 end}
Collection.setup(state)
Budget.STREAK_NOTE = 1
AutocrystalProfiler = {note = reject}
assert(not Warmup.has_jobs())
Budget.enabled, Budget.hold, Budget.holdFrame = true, "Left", 42
local order = {}
Warmup.register("slow", function()
    assert(Budget.quiet and Warmup.running)
    order[#order + 1] = "slow"
    wall = 0.002
    Budget.check()
    assert(frame == 42)
    wall = 0.003
    Budget.check()
    now = now + 0.010
end)
Warmup.register("bad", function() error("expected failure") end)
Warmup.register("collection", function() Collection.box(Collection.current_box()) end, Collection.battle_stamp)
Warmup.register("next", function() order[#order + 1] = "next" end)
assert(Warmup.has_jobs())
Warmup.step()
assert(Budget.enabled and frame == 43 and Budget.passed == 1 and forbidden == 0)
assert(Warmup.stats.runs == 1 and Warmup.stats.seconds == 0.010)
Warmup.step()
assert(table.concat(order) == "slownext" and reads == 1)
assert(Warmup.stats.jobs.bad.failures == 1)
Warmup.step()
assert(Warmup.stats.runs == 4)
version = 1
Warmup.step()
assert(Warmup.stats.runs == 5 and reads == 2)
Budget.mark()
Collection.all()
assert(reads == 15, "only the other 13 boxes should decode")
Collection.all()
assert(reads == 15, "unchanged boxes should all hit")
assert(Warmup.has_jobs())
Warmup.step()
Warmup.step()
assert(Warmup.stats.runs == 5 and Warmup.stats.jobs.collection.failures == 0)
Warmup.clear()
local slices, before = 0, frame
Warmup.register("sliced", function()
    for i = 1, 3 do
        slices = i
        wall = wall + 0.004
        Budget.check()
    end
end, nil, true)
for i = 1, 4 do
    Budget.mark()
    Warmup.step()
    assert(slices == math.min(i, 3) and frame == before)
end
assert(not Warmup.pending())
Warmup.clear()

Warmup.register("catch", function()
    wall, now = wall + 0.010, now + 0.010
    Budget.check()
    if not Warmup.stats.jobs.catch then version = 2 end
end, Collection.battle_stamp)
Warmup.step()
version = 1 -- Even if the original key returns, the interrupted job must retry.
Warmup.step()
Warmup.step()
assert(Warmup.stats.jobs.catch.runs == 2 and Warmup.stats.jobs.catch.failures == 0)
Warmup.clear()

assert(not Warmup.has_jobs() and not Budget.quiet and not Warmup.running)
assert(forbidden == 0)
state.gs_where = {}
assert(Collection.battle_stamp() == true)
Warmup.register("late", function() now = now + 0.006 end, function()
    now = now + 0.005
    return true
end)
Warmup.step()
assert(not Warmup.stats.jobs.late)
Warmup.clear()
Warmup.register("wall", function() now = now + 0.006 end)
Warmup.register("later", reject)
Warmup.step()
assert(math.abs(Warmup.stats.jobs.wall.seconds - 0.006) < 1e-9 and forbidden == 0)
assert(Budget.enabled and Budget.hold == "Left" and Budget.holdFrame == 42)
Warmup.clear()
state.gs_where = nil
local Screen = require("data.screen")
local Fighter = require("data.fighter")
local i, menus, cursors = 1, 0, 0
local texts = {"Wild shiny appeared!", "It broke free!", "MON was caught!", "Give a nickname?", "Sent to PC", "Done"}
Screen.menu_waiting = function() menus = menus + 1 return false end
Screen.cursor = function() cursors = cursors + 1 end
Screen.yes_no_waiting = function() return false end
state.in_battle = function() return i <= 4 end
state.overworld = function() return true end
local runs = {}
Warmup.register("box", function()
    runs[#runs + 1] = i
    Collection.box(Collection.current_box())
end, Collection.battle_stamp)
Fighter.setup({chart = {}}, state, {
    waiting = function() return texts[i] ~= nil end,
    advance = function()
        if i == 4 then version = version + 1 end
        i = i + 1
        return 1
    end,
})
Fighter.screen_text = function() return texts[i] end
assert(Fighter.fight({catch = true}) == "won")
assert(table.concat(runs) == "35" and not Warmup.pending())
assert(menus == 3 and cursors == 2) -- one initial menu check, two pending waits
local before = reads
Collection.all()
assert(reads == before)
-- Already warm at confirmation, then the box grows before a generic wait.
i = 1
state.read8 = function(addr) return addr == 0xDCD7 and 6 or 0 end
Collection.box_count = function() return i >= 5 and 1 or 0 end
texts[5] = "Transfer complete"
assert(Fighter.fight({catch = true}) == "won")
assert(table.concat(runs) == "355" and not Warmup.pending())
Warmup.clear()

AutocrystalProfiler = nil
local line
package.loaded["data.paths"] = {log_path = function() return "mock-log" end}
local open = io.open
io.open = function(path, ...)
    if path ~= "mock-log" then return open(path, ...) end
    return {seek = function() return 0 end, close = function() end,
        write = function(_, value) line = value end}
end
Budget.BUDGET = 0
local function start() Budget.check() end
local function scan() Budget.check() end
start()
scan()
scan()
Warmup.register("quiet", function()
    for _ = 1, 4 do Budget.check() Budget.mark() end
end)
Warmup.step()
assert(not line)
Budget.mark()
io.open = open
assert(line and line:find("3 frames standing - mostly in scan (2), start (1) - began in ", 1, true), line)
-- A reported shiny must keep its entire intro free of warm-up jobs.
do
    local walker = require("data.walker")
    local ticks, jobs, menu
    walker.setup({}, {
        in_battle=function() return true end, read8=function() return 1 end,
    }, {
        waiting=function() return false end,
        advance=function()
            ticks = ticks + 1
            if ticks == 6 then menu() end
            return 1
        end,
    }, {RegisterROMHook=function(_, fn) menu = fn end})
    walker.on_encounter = function() end
    walker.screen = nil
    package.loaded["data.warmup"] = {step=function() jobs = jobs + 1 end}
    for _, shiny in ipairs({true, false}) do
        AutocrystalLastEncounterKey = nil
        ticks, jobs = 0, 0
        walker.enemy_shiny = function() return shiny end
        assert(walker.run_from_wild(true) == (shiny and "shiny" or "menu"))
        assert(jobs == (shiny and 0 or 2))
    end
end
print("warmup_test passed")
