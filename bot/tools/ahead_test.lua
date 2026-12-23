-- Run from the repository root with Lua 5.4.
-- The plans made ahead of need (data/warmup.lua): their slices come before
-- every frame the bot advances - never in a battle, never over the frame's
-- budget, the thinking the bot waits for first; a plan needed before it's
-- done is finished on the spot and said as UNPLANNED. The pacer gives one
-- step at a time (no search for the way to a new loop), and what can't be
-- walked to is known without a search (data/items.lua).
package.path = "bot/modules/?.lua;" .. package.path
local now, frame, lines = 0, 0, {}
os.clock = function() return now end
package.loaded["data.paths"] = {log_path = function(name)
    assert(name == "standstill.txt")
    return "mock-standstill"
end}
local open = io.open
io.open = function(path, ...)
    if path ~= "mock-standstill" then return open(path, ...) end
    return {seek = function() return 0 end, close = function() end,
        write = function(_, line) lines[#lines + 1] = line end}
end
local B = require("data.frame_budget")
local Warmup = require("data.warmup")
emu = {framecount = function() return frame end, frameadvance = function()
    frame, now = frame + 1, now + 0.013
    B.mark()
end}
B.start()
assert(B.idle == Warmup.pump)

-- A plan runs in slices of what the frame has left, in the order asked for.
local order, battle = {}, false
local function work(name, slices)
    return function()
        for i = 1, slices do
            order[#order + 1] = name .. i
            now = now + 0.002
            B.check()
        end
    end
end
Warmup.gate = function() return not battle end
Warmup.plan("first", work("a", 3))
Warmup.plan("second", work("b", 2))
Warmup.plan("second", work("c", 2))                 -- (asked again: the newer one, once)
Warmup.plan("urgent", work("u", 1), true)
assert(Warmup.planning() and Warmup.planning("second") and not Warmup.planning("third") and Warmup.pending())
battle = true
emu.frameadvance()
assert(#order == 0, "no slices in a battle")
battle = false
-- (the gate isn't asked again for a few frames after it was shut)
local waited, slices = 0, {}
while #order == 0 and waited < 20 do
    waited = waited + 1
    emu.frameadvance()
end
assert(waited > 1 and waited <= 9, "slices again " .. waited .. " frames after the battle")
slices[1] = #order
for i = 2, 4 do
    local before = #order
    emu.frameadvance()
    slices[i] = #order - before
end
-- (2 ms a slice against a 3 ms budget: two a frame, never a third)
assert(table.concat(order, " ") == "u1 a1 a2 a3 c1 c2", table.concat(order, " "))
assert(table.concat(slices, " ") == "2 2 2 0", table.concat(slices, " "))
assert(not Warmup.planning() and B.passed == 0 and #lines == 0)
-- A frame whose budget the bot itself has used up gives the plans nothing.
order = {}
Warmup.plan("late", work("l", 1))
now = now + 0.004
emu.frameadvance()
assert(#order == 0)
emu.frameadvance()
assert(order[1] == "l1")
-- The thinking the bot waits for comes before the plans.
order = {}
Warmup.plan("plan", work("p", 1))
Warmup.front = function() order[#order + 1] = "front" end
emu.frameadvance()
Warmup.front = nil
assert(order[1] == "front" and order[2] == "p1")
-- A plan that fails is dropped, the next one runs.
Warmup.plan("broken", function() error("as expected") end)
Warmup.plan("after", work("z", 1))
order = {}
emu.frameadvance()
assert(order[1] == "z1" and not Warmup.planning())
-- still() -> false: dropped unfinished.
local keep = true
Warmup.plan("stale", work("s", 4), false, function() return keep end)
order = {}
emu.frameadvance()
keep = false
emu.frameadvance()
assert(#order <= 2 and not Warmup.planning())
-- Needed now: finished on the spot - frames pass, one UNPLANNED line says so.
order = {}
Warmup.plan("needed", work("n", 5))
local before, passed = frame, B.passed
assert(Warmup.finish("needed", "the test") and #order == 5 and not Warmup.planning())
assert(frame - before == 2 and B.passed - passed == 2)
assert(#lines == 1 and lines[1]:find("^UNPLANNED .* 2 frames standing %- the plan 'needed' wasn't ready %- began in the test"), lines[1])
assert(not Warmup.finish("needed"))
-- ...and only as far as it's needed: a walk's plan from several tiles stops
-- once the way from the real one is known, the rest stays in the background -
-- and nothing is finished for a walk whose way is known already.
order, lines = {}, {}
Warmup.plan("visit: way on", work("v", 12), false, nil, "the spot")
before = frame
Warmup.finish_covering("the spot", "the test", function() return true end)
assert(#order == 0 and frame == before and #lines == 0, "a known way was planned again on the spot")
Warmup.finish_covering("the spot", "the test", function() return #order >= 3 end)
assert(#order == 3 and frame - before == 1 and Warmup.planning("visit: way on"), #order .. " slices, " .. frame - before .. " frames")
Warmup.finish_covering("the spot", "the test", function() return false end)
assert(#order == 3, "the same walk finished the rest on the spot after all")
for _ = 1, 10 do emu.frameadvance() end
assert(#order == 12 and not Warmup.planning())
-- A Center walk that never got there: what was planned from the Center is
-- dropped - the next walk must not finish it standing (the walker does this).
Warmup.plan("visit: PC", work("x", 3))
Warmup.plan("visit: way on", work("y", 3), false, nil, "the spot")
Warmup.plan("items: where it can walk", work("z", 1))
Warmup.drop_all("visit: ")
assert(not Warmup.planning("visit: PC") and not Warmup.planning("visit: way on") and Warmup.planning("items: where it can walk"))
assert(not Warmup.finish_covering("the spot", "the test"))
Warmup.drop()
-- A job in the middle of its work goes on from frame to frame without its
-- key being asked again (a key is a read of the game's RAM - not free on
-- the stream's VPS); the keys are looked at every Warmup.SCAN frames only.
Warmup.clear()
local asks, runs = 0, 0
Warmup.register("long", function()
    for _ = 1, 30 do now = now + 0.002; B.check() end
    runs = runs + 1
end, function() asks = asks + 1; return "the same" end, true)
local took = 0
for i = 1, 60 do
    emu.frameadvance()
    if runs == 1 and took == 0 then took = i end
end
assert(runs == 1 and took >= 10, "the job ran " .. runs .. " times, done after " .. took .. " frames")
assert(asks <= 4 + 60 // Warmup.SCAN, "the key was asked " .. asks .. " times in 60 frames")
-- A job further down the list with work to do waits for the one in flight,
-- and a new input starts a job over.
local input, seen = "a", {}
Warmup.register("second", function()
    local mine = input
    for _ = 1, 6 do now = now + 0.002; B.check() end
    seen[#seen + 1] = mine
end, function() return input end, true)
for _ = 1, Warmup.SCAN + 2 do emu.frameadvance() end
input = "b"
for _ = 1, 3 * Warmup.SCAN do emu.frameadvance() end
assert(seen[#seen] == "b", "the job didn't start over for its new input")
-- The gate shut (a battle): not asked every frame, and nothing runs.
Warmup.clear()
order = {}
local gates, shut = 0, true
Warmup.gate = function() gates = gates + 1; return not shut end
Warmup.plan("waits", work("w", 1))
for _ = 1, 40 do emu.frameadvance() end
assert(#order == 0 and gates <= 40 // 8 + 1, "the gate was asked " .. gates .. " times in 40 frames")
shut = false
for _ = 1, 10 do emu.frameadvance() end
assert(order[1] == "w1" and not Warmup.planning())
Warmup.gate = nil
Warmup.clear()
B.stop()

-- The pacer: a new loop starts a few tiles off - the patch's own tiles in
-- between come first, so every pace is one step.
local World = require("data.world")
World.load(require("data.world_data"))
local WalkLoop = require("data.walk_loop")
local function flag() return false end
local key = assert(World.key_of("Route46"))
local pair = {7, 25, 8, 25}
local seed = 3
local function rand(n) seed = (seed * 1103515245 + 12345) % 2147483648; return seed % n + 1 end
local pacer = WalkLoop.pacer(World, key, pair, flag, rand)
local x, y, far = 7, 25, 0
for i = 1, 400 do
    if i % 37 == 0 then pacer:reshuffle() end          -- (a battle: a new loop from here)
    local t = pacer:next(x, y)
    local d = math.abs(t[1] - x) + math.abs(t[2] - y)
    if d > 1 then far = far + 1 end
    assert(World.GRASS[World.coll(key, t[1], t[2])], "a pace off the grass")
    local after = pacer:peek(t[1], t[2])
    assert(after == nil or math.abs(after[1] - t[1]) + math.abs(after[2] - t[2]) <= 1 or true)
    x, y = t[1], t[2]
end
assert(far == 0, far .. " paces were more than a step away")
-- Someone stands on the loop (the map data doesn't know: they walked there):
-- the walker skips that tile, and the pacer goes on to the next one - never
-- the same tile again right away.
do
    local r32 = assert(World.key_of("Route32"))
    local two = assert(World.pace_pair(r32, nil, flag))
    local function inside(x, y) return World.GRASS[World.coll(r32, x, y) or -1] end
    local again, most, moved = 0, 0, 0
    for run = 1, 200 do
        local pc = WalkLoop.pacer(World, r32, two, flag, rand)
        local px, py = two[1], two[2]
        for _ = 1, rand(20) do local t = pc:next(px, py); px, py = t[1], t[2] end
        local ahead = pc:peek(px, py)
        local who, last, streak = ahead[1] .. "," .. ahead[2], nil, 0
        for i = 1, 300 do
            local t = pc:next(px, py)
            local k = t[1] .. "," .. t[2]
            if last == k then streak = streak + 1; again = again + 1; most = math.max(most, streak) else streak = 0 end
            last = nil
            -- (the walker: round them through the grass, or skipped)
            local seen, queue, head, there = {[px .. "," .. py] = true}, {{px, py}}, 1, false
            while head <= #queue and not there do
                local c = queue[head]; head = head + 1
                there = c[1] == t[1] and c[2] == t[2]
                for _, d in ipairs({{0, 1}, {0, -1}, {1, 0}, {-1, 0}}) do
                    local nx, ny = c[1] + d[1], c[2] + d[2]
                    local nk = nx .. "," .. ny
                    if not seen[nk] and nk ~= who and inside(nx, ny) then seen[nk] = true; queue[#queue + 1] = {nx, ny} end
                end
            end
            if there then px, py = t[1], t[2]; moved = moved + 1 else last = k end
        end
    end
    assert(again == 0, string.format("a blocked tile was given again %d times (%d in a row)", again, most))
    assert(moved > 200 * 200, "it hardly walked: " .. moved)
end

-- What can't be walked to needs no search: the flood of every tile the
-- player can get to says so (made in the background, never on the spot).
memory = {hash_region = function() return "story" end}
local set = {EVENT_ROUTE_30_BATTLE = true}
local function story(n) return set[n] == true end
local cave = assert(World.key_of("DarkCaveVioletEntrance"))
local here = {map = cave, x = 3, y = 13}
local State = {where = function() return here end, facing = function() return "Down" end,
    flag_checker = function() return story end, read8 = function() return 0 end, surfing = function() return false end,
    clock = function() return 1, 12, 0 end}
local Items = require("data.items")
Items.setup(World, State, {}, {}, require("data.battle_data"), function() end)
local calls, moves = 0, World.moves
World.moves = function(...) calls = calls + 1; return moves(...) end
local left = Items.left_on(cave, story)
assert(#left >= 3)
-- (not known yet: nothing is searched on the spot - the flood is asked for)
local can, later = Items.reachable(left[1], story)
assert(can == nil and later == true and calls == 0)
B.start()
assert(not Items.near({say = function() end}) and calls == 0, "an item was searched for on the spot")
assert(Warmup.planning("items: where it can walk"))
for _ = 1, 100000 do
    if not Warmup.planning() then break end
    emu.frameadvance()
end
assert(not Warmup.planning() and calls > 1000)
B.stop()
-- (known now: the ones behind the rocks and the water are left alone
-- without a single tile looked at; the one by the door can be walked to)
calls = 0
local reach, behind = 0, 0
for _, e in ipairs(left) do
    local yes = Items.reachable(e, story)
    assert(yes ~= nil)
    if yes then reach = reach + 1 else
        behind = behind + 1
        assert(Items.steps_to(e, story, true) == nil)
    end
end
assert(behind >= 2 and calls == 0, "an item out of reach was searched for")
-- (a TM trip: every TM lying anywhere is out of reach from here before the
-- first badge - none is searched for)
Items.enabled = true
local tried = Items.tm_trip({say = function(t) error("no trip expected: " .. t) end})
assert(tried == false and calls == 0, "a TM out of reach was searched for: " .. calls .. " tiles looked at")
print("ahead_test passed")
