-- Run from the repository root with Lua 5.4.
local Walker = dofile("bot/modules/data/walker.lua")
local now = os.time()
os.time = function() return now end
local function tile(map, x, y)
    return {map=map, x=x, y=y or 0, dir="Right", kind="step"}
end
local goal = tile("C", 1)
local original = {tile("A",1), tile("B",0)}
for x = 1, 8 do original[#original+1] = tile("B",x) end
original[11], original[12] = tile("C",0), goal
local pos, mode, battle, calls, lines
local function no() return false end
local State = {
    where=function() return pos end, facing=function() return "Right" end,
    flag_checker=function() return no end, surfing=no, script_running=no,
    in_battle=function() return battle end,
    people=function()
        if (mode == "person" or mode == "fallback") and pos.map == "B" then return {["6,0"]=true} end
        return {}
    end,
}
local World = {data={}, map=function(k)
    local objs = k == mode and {{4, 0, "BOULDER", "STRENGTH_BOULDER"}} or {}
    return {name=k, objs=objs}
end, describe=function() return "" end}
function World.route(start, dest, opts)
    calls = calls + 1
    assert(opts.cut and opts.trainers and opts.surf)
    if mode == "approach" then
        -- (a walk across the spot's own map: an ordinary plan - not the
        -- pacing's rules, not round where people stand right now)
        assert(start.map == "B" and dest.map == "B" and not opts.pacing and not opts.live)
        local way = {}
        for x = start.x + 1, dest.x do way[#way+1] = tile("B",x) end
        return way
    end
    if mode == "pace" then
        if start.map == "C" then
            assert(opts.pacing and opts.live.C)
            return {goal}
        end
        assert(not opts.pacing and not opts.live)
        return original
    end
    if mode == "B" or mode == "C" or mode == "zero" then
        local live = mode ~= "B" or start.map == "B"
        assert((opts.live and opts.live[start.map] ~= nil or false) == live)
        local tail = {}
        local first = ({A=1, B=3, C=12})[start.map]
        for i = first, #original do tail[#tail+1] = original[i] end
        return tail
    end
    if calls == 1 then
        assert(dest == goal and not opts.live and opts.slack == 1)
        if mode == "remembered" then
            assert(opts.block.B["6,0"])
            return {tile("D",0), goal}
        end
        assert(not (opts.block.B and opts.block.B["6,0"]))
        return original
    end
    assert(opts.live.B["6,0"])
    if mode == "fallback" then
        if calls <= 3 then
            assert(opts.limit == (calls == 2 and 256 or 2000))
            assert(dest.map == "B" and dest.x == 7 and opts.slack == 0)
            return nil
        end
        assert((calls == 4 or calls == 5) and dest == goal and not opts.limit and opts.slack == 1)
    else
        assert(mode == "person" and calls == 2)
    end
    assert(start.map == "B" and start.x == 2)
    if mode == "person" then
        assert(dest.map == "B" and dest.x == 7 and opts.slack == 0 and opts.limit <= 512)
    end
    local patch = {}
    for x = 2, 7 do patch[#patch+1] = tile("B",x,1) end
    patch[#patch+1] = tile("B",7)
    if mode == "fallback" then
        for i = 10, 12 do patch[#patch+1] = original[i] end
    end
    return patch
end
Walker.setup(World, State, nil, {RegisterROMHook=no})
-- Stand in for emulator input and RAM checks, leaving M.go's loop intact.
local function stub(name, fn)
    for i = 1, 100 do
        if debug.getupvalue(Walker.go,i) == name then
            debug.setupvalue(Walker.go,i,fn)
            return
        end
    end
    error(name)
end
stub("data_matches", function() return true end)
stub("interruptions", function() battle = false end)
local interrupted
stub("do_move", function(mv)
    if pos.map == mv.map then assert(math.abs(pos.x-mv.x)+math.abs(pos.y-mv.y) == 1) end
    assert(not State.people()[mv.x..","..mv.y])
    if mode == "fallback" and calls == 4 then return "elsewhere" end
    if not interrupted and mv.map == "B" and mv.x == 3 and (mode == "before" or mode == "after") then
        interrupted, battle = true, true
        if mode == "after" then pos = mv end
        return "interrupted"
    end
    pos = mv
    return "ok"
end)
for _, scenario in ipairs({"clear","person","before","after","fallback","remembered","expired"}) do
    if scenario == "remembered" then now = now + 89 end
    if scenario == "expired" then now = now + 1 end
    pos, mode, battle, calls, lines, interrupted = tile("A",0), scenario, false, 0, 0, false
    Walker.plans, Walker.plans_reused, Walker.plans_detoured = 0, 0, 0
    assert(Walker.go(goal, {cut=true, trainers=true, surf=true, slack=1, bike=false,
        say=function(s) if s:match("^Walking to") then lines = lines + 1 end end}))
    local patches = mode == "person" and 1 or 0
    local fallback = mode == "fallback" and 1 or 0
    assert(calls == 1 + patches + 4*fallback and Walker.plans == 1 + 2*fallback and lines == 1)
    assert(interrupted == (mode == "before" or mode == "after"))
    local reused = mode == "remembered" and 1 or interrupted and 3 or 2
    assert(Walker.plans_detoured == patches and Walker.plans_reused == reused)
    assert(#original == 12 and original[8].x == 6 and original[8].y == 0)
end
-- Enter a boulder map, target one, or force live planning with zero slack.
for _, scenario in ipairs({"B", "C", "zero"}) do
    pos, mode, calls = tile("A",0), scenario, 0
    Walker.plans_reused = 0
    assert(Walker.go(goal, {cut=true, trainers=true, surf=true, bike=false,
        slack=scenario == "zero" and 0 or 1, say=no}))
    assert(calls == 3 and Walker.plans_reused == 0)
end
-- The walk TO a pacing spot is planned once and followed onto the spot's
-- own tile: no new search on arriving in its map (the player stood for it).
pos, mode, calls, goal.pacing = tile("A",0), "pace", 0, true
assert(Walker.go(goal, {cut=true, trainers=true, surf=true, bike=false, say=no}))
assert(calls == 1 and pos == goal)
-- A pace that starts on the spot's map goes by the pacing's own rules.
pos, calls = tile("C",0), 0
assert(Walker.go(goal, {cut=true, trainers=true, surf=true, bike=false, say=no}))
assert(calls == 1 and pos == goal)
-- A pace that turned into a trip - a heal on the way, the player now on
-- another map: back to the caller ("away"), no way worked out from there.
do
    pos, calls = tile("C",0), 0
    Walker.bag = {party=function() return {} end, lead=function()
        pos = tile("A",0)       -- (as a Center visit would leave it)
        return nil
    end}
    local done, how = Walker.go(goal, {cut=true, trainers=true, surf=true, bike=false, say=no, noTopUp=true})
    Walker.bag = nil
    assert(done and how == "away" and calls == 0 and pos.map == "A")
end
goal.pacing = nil
-- The caller breaks a walk off between two steps (goal.pause) and takes it
-- up again: the same plan from where it stands - no second search, no
-- second "Walking to".
do
    pos, mode, calls, lines = tile("A",0), "clear", 0, 0
    Walker.plans_reused = 0
    local steps, pauses = 0, 0
    local o = {cut=true, trainers=true, surf=true, slack=1, bike=false,
        say=function(text) if text:match("^Walking to") then lines = lines + 1 end end}
    goal.pause = function() steps = steps + 1; return steps == 4 or steps == 9 end
    for _ = 1, 5 do
        local done, how = assert(Walker.go(goal, o))
        if how ~= "paused" then break end
        pauses = pauses + 1
        assert(pos ~= goal)
    end
    assert(pos == goal and pauses == 2 and calls == 1 and lines == 1, calls)
    -- (another goal after a pause: its own plan - the kept way is dropped)
    pos, calls, steps = tile("A",0), 0, 3
    local done, how = Walker.go(goal, o)
    assert(done and how == "paused" and calls == 1)
    goal.pause = nil
    pos, mode = tile("A",0), "B"
    local other = tile("C",0)
    assert(Walker.go(other, {cut=true, trainers=true, surf=true, slack=1, bike=false, say=no}))
    assert(calls > 1 and pos.map == "C" and pos.x == 0)
    -- (a loop tile further off on the spot's own map - goal.approach: a
    -- walk like the one from another map, planned once without the
    -- pacing's rules, broken off and picked up again the same way)
    pos, mode, calls, steps = tile("B",0), "approach", 0, 0
    local far = tile("B",6)
    far.pacing, far.approach = true, true
    far.pause = function() steps = steps + 1; return steps == 2 end
    local ended, why = Walker.go(far, o)
    assert(ended and why == "paused" and calls == 1 and pos.x == 2)
    far.pause = nil
    assert(Walker.go(far, o) and pos.map == "B" and pos.x == 6 and calls == 1)
end
-- A displaced rock blocks the return path. Never retry without live objects.
pos, mode, calls = tile("B",2), "B", 0
State.people = function() return {["6,0"]=true} end
World.route = function(_, _, opts)
    calls = calls + 1
    assert(opts.live.B["6,0"])
    return nil, "blocked"
end
local ok, why = Walker.go(tile("B",7), {slack=0, bike=false, say=no})
assert(not ok and why == "no route: blocked" and calls == 1)
print("walker_plan_test passed")
