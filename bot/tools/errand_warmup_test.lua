-- Run from the repository root with Lua 5.4.
package.path = "bot/modules/?.lua;" .. package.path
-- (the standstill log: a stand-in - a test never writes the bot's own logs)
package.loaded["data.paths"] = {log_path = function(name) return "mock-log:" .. tostring(name) end}
do
    local open = io.open
    io.open = function(path, ...)
        if type(path) ~= "string" or path:sub(1, 9) ~= "mock-log:" then return open(path, ...) end
        return {seek = function() return 0 end, close = function() end, write = function() end,
            read = function() return nil end, lines = function() return function() return nil end end}
    end
end
local World, Walker = require("data.world"), require("data.walker")
local Joey, Mart = require("data.joey"), require("data.mart")
local Warmup = require("data.warmup")
World.load(require("data.world_data"))
local epoch = 1
memory = {hash_region = function() return tostring(epoch) end}
local function no() return false end
local State = {flag_checker = function() return no end, surfing = no, in_battle = no}
Walker.setup(World, State, nil, {RegisterROMHook=no}, nil, nil, nil, Mart)
Joey.setup(State, World, Walker, nil, Mart)
local start = {map=World.key_of("Route30"), x=3, y=28, face="Right"}
local opts = {trainers=true, cut=true}
local map, spot
State.where = function() return start end
State.facing = function() return start.face end
Warmup.register_errands(World, State, Walker, function() return map, opts, Joey.shop_skip, spot end)
assert(not Warmup.pending())
map = start.map
Warmup.step(true)
assert(not Warmup.stats.jobs["hunt errands"])
for _ = 1, 20 do Warmup.step() end
assert(Warmup.stats.jobs["hunt errands"].failures == 0 and not Warmup.pending())
start.x = 4
assert(not Warmup.pending())
start.x = 3
-- Replay the actual supply trip without the pacing Cut override. A miss
-- will expand nodes in World.search even if the returned route is right.
World._stats = {exp=0, costT=0, costN=0}
local c = assert(Walker.nearest_center(start, no, Joey.shop_skip()))
assert(World.map(c.key).name == "CherrygrovePokecenter1F")
local function talk(from, map, npc)
    local tiles = World.talk_spots(map, npc[1], npc[2])
    local path = assert(World.route(from, {map=map, tiles=tiles},
        {flag=no, trainers=true, block=Walker.route_block()}))
    local last = path[#path]
    for _, t in ipairs(tiles) do
        if t[1] == last.x and t[2] == last.y then
            return {map=map, x=t[1], y=t[2], face=t[3]}
        end
    end
    error("missed counter")
end
local nurse = talk(start, c.key, c.nurse)
local shop = Mart.shop_of("Cherrygrove", World)
talk(nurse, shop.key, shop.clerks[1])
assert(World._stats.exp == 0, World._stats.exp)
epoch = epoch + 1
assert(Warmup.pending())
talk(start, c.key, c.nurse)
assert(World._stats.exp > 0)
-- A different hunt map, its trips planned from the spot's own tile. From
-- any tile it paces on, the way to Joey, the way back to the spot, the
-- Center near the spot and the one near Joey are all there - no search.
local grass = {map=World.key_of("Route46"), x=5, y=26, face="Down"}
start, map, opts, spot = grass, grass.map, {trainers=true}, {map=grass.map, x=7, y=25}
local B = require("data.frame_budget")
B.BUDGET = 0.001
B.start()
local function prepare(name)
    local runs = Warmup.stats.jobs[name] and Warmup.stats.jobs[name].runs or 0
    for n = 1, 20000 do
        B.mark()
        Warmup.step(false, name)
        if Warmup.stats.jobs[name] and Warmup.stats.jobs[name].runs > runs then return n end
    end
    error(name .. " did not finish")
end
local errands = prepare("hunt errands")
local steps = prepare("Joey")
-- (it paces on: nothing to plan again; the phone rings: a look, no search)
grass.x, grass.y, grass.face = 8, 24, "Left"
assert(not Warmup.pending())
Warmup.begin_call()
print("errand slices", errands, "Joey warm slices", steps, "call slices", prepare("Joey"))
assert(B.passed == 0 and Warmup.stats.jobs.Joey.failures == 0)
B.stop()
local calls, moves = 0, World.moves
World.moves = function(...) calls = calls + 1; return moves(...) end
World._stats = {exp=0, costT=0, costN=0}
local joey = talk(grass, World.key_of("Route30"), {2, 28})
assert(Walker.warm_walk(joey, {map=grass.map, x=spot.x, y=spot.y}, {trainers=true}))
assert(World._stats.exp == 0 and calls == 0, "Joey trip was not ready")
local near = assert(Walker.nearest_center(grass, no))
talk(grass, near.key, near.nurse)
local shopCenter = assert(Walker.nearest_center(grass, no, Joey.shop_skip()))
talk(grass, shopCenter.key, shopCenter.nurse)
assert(World._stats.exp == 0 and calls == 0, "the Center trip was not ready from another tile of the spot")
local hurt = assert(Walker.nearest_center(joey, no))
talk(joey, hurt.key, hurt.nurse)
assert(World._stats.exp == 0 and calls == 0, "the Center from Joey's side was not ready")

-- A Center visit: while it walks to the nurse, the walks after it are
-- planned from the very tiles they start on - the Mart's counter from the
-- nurse's, the PC from both, and the caller's way on from each of them.
package.loaded["data.pc"] = {PC_TILE = 0x93}
Walker.teamer = {}
emu = {framecount = function() return 0 end, frameadvance = function() B.mark() end}
B.start()
local wayOn = {}
local home = {map=grass.map, x=spot.x, y=spot.y}
local visit = {trainers=true, warmGoal=Walker.goal_tag(home), warmReturn=function(from)
    wayOn[#wayOn + 1] = from
    Walker.warm_walk(from, home, {trainers=true})
end}
World.moves = moves
-- (and where the walk the visit interrupts goes on to - Joey's tile here)
local joeyTiles = World.talk_spots(World.key_of("Route30"), 2, 28)
local onTo = {map=World.key_of("Route30"), tiles=joeyTiles}
Walker._plan_visit(shopCenter, visit, onTo)
assert(Warmup.planning("visit: PC") and Warmup.planning("visit: way on") and Warmup.planning("visit: walk on"))
for _ = 1, 20000 do
    if not Warmup.planning() then break end
    B.mark()
    Warmup.pump()
end
assert(not Warmup.planning(), "the visit's plans never finished")
B.stop()
World.moves = function(...) calls = calls + 1; return moves(...) end
calls, World._stats = 0, {exp=0, costT=0, costN=0}
local counter = talk(grass, shopCenter.key, shopCenter.nurse)
local shopNow = Mart.shop_of("Cherrygrove", World)
local clerk = talk(counter, shopNow.key, shopNow.clerks[1])
local function to_pc(from)
    local tiles = Walker.pc_spots(shopCenter.key)
    assert(#tiles > 0)
    local path = assert(World.route(from, {map=shopCenter.key, tiles=tiles}, {flag=no, trainers=true, block=Walker.route_block()}))
    local last = path[#path] or from
    return {map=shopCenter.key, x=last.x, y=last.y, face="Up"}
end
local pcFromNurse, pcFromMart = to_pc(counter), to_pc(clerk)
for _, from in ipairs({counter, clerk, pcFromNurse, pcFromMart}) do
    assert(Walker.warm_walk(from, home, {trainers=true}))
    assert(World.route(from, onTo, {flag=no, trainers=true, block=Walker.route_block()}))
end
assert(World._stats.exp == 0 and calls == 0, "a walk of the Center visit was not planned ahead")
assert(#wayOn >= 3)
-- A walk that starts before its plan is done has the rest of it finished
-- first (the player stands for that - said as UNPLANNED), not searched twice.
B.start()
local ran = false
Warmup.plan("late", function() ran = true end, false, nil, Walker.goal_tag(home))
assert(Warmup.finish_covering(Walker.goal_tag(home), "the test") and ran and not Warmup.planning())
assert(not Warmup.finish_covering(Walker.goal_tag(home), "the test"))
B.stop()
print("errand warmup passed")
