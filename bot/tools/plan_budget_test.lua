-- Run from the repository root with Lua 5.4.
package.path = "bot/modules/?.lua;" .. package.path
local now, frame, lines = 0, 0, {}
os.clock = function() return now end
local B = require("data.frame_budget")
package.loaded["data.paths"] = {log_path = function(name)
    assert(name == "standstill.txt")
    return name
end}
io.open = function()
    return {seek=function() return 0 end, close=function() end,
        write=function(_, line) lines[#lines+1] = line end}
end
emu = {framecount=function() return frame end, frameadvance=function()
    frame, now = frame + 1, now + 0.013
    B.mark()
end}
local function work(n)
    for i = 1, n do
        B.phase.moves = B.phase.moves + 1
        now = now + 0.004
        B.check()
    end
end
local flood = B.profile("flood", work)
local pick = B.profile("pick", function()
    work(1)
    flood(20)
    return nil, 2, nil
end)
local route = B.profile("route", work, function() return "Route30->Route36" end)
B.start()
local result = table.pack(pick())
assert(result.n == 3 and result[2] == 2)
route(10)
assert(#lines == 0)
for i = 1, 4 do emu.frameadvance() end
assert(#lines == 1)
local line = lines[1]
-- Thinking on the spot: one line, UNPLANNED first, the frames stood, what
-- was planned and who asked.
assert(line:find("^UNPLANNED %d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d 31 frames standing %- plan Route30%->Route36: "), line)
assert(line:find("pick x1 1 moves/4 ms/1f",1,true))
assert(line:find("flood x1 20 moves/80 ms/20f",1,true))
assert(line:find("route x1 10 moves/40 ms/10f - mostly in ",1,true))
assert(line:find(" - began in ",1,true))
route(30)
B.stop()
assert(#lines == 2 and lines[2]:find("30 frames standing - plan Route30->Route36: route x1 30 moves/120 ms/30f",1,true), lines[2])
assert(B.unplanned.lines == 2 and B.unplanned.frames == 61 and #B.notes == 2)
-- A caller's own note, and a single frame let pass: no line for that one.
B.note_unplanned(7, "the plan 'visit: PC' wasn't ready", "walker.go")
assert(#lines == 3 and lines[3]:find("^UNPLANNED .* 7 frames standing %- the plan 'visit: PC' wasn't ready %- began in walker.go\n$"))
B.start()
route(1)
for i = 1, 4 do emu.frameadvance() end
B.stop()
assert(#lines == 3 and B.passed == 62)

-- The background plans' turn: before every frame the bot advances (what's
-- left of the budget is theirs to look at - once they have something to
-- do: tools/ahead_test.lua) - not while the budget is off, and never from
-- inside a background coroutine.
local idled = 0
B.idle = function() idled = idled + 1 end
B.start()
emu.frameadvance()
emu.frameadvance()
assert(idled == 2)
B.enabled = false
emu.frameadvance()
assert(idled == 2)
B.enabled = true
local co = coroutine.create(function() emu.frameadvance() end)
B.worker = co
local ok, err = coroutine.resume(co)
B.worker = nil
assert(not ok and tostring(err):find("inside a background plan", 1, true), err)
B.stop()
B.idle = nil
print("Planner accounting passed")
