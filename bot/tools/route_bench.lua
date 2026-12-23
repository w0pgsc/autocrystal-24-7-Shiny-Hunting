-- Run from the repository root with Lua 5.4. Real Crystal collisions,
-- synthetic all-set flags. Timings are local CPU time, not emulator FPS.
package.path = "bot/modules/?.lua;" .. package.path
local W = require("data.world")
W.load(require("data.world_data"))
local epoch = "a"
memory = {hash_region = function() return epoch end}
local s = {map=W.key_of("Route30"), x=3, y=28, face="Left"}
local g = {map=W.key_of("Route36"), x=48, y=8}
local flags = 0
local moves, visits = W.moves, {}
W.moves = function(map, ...)
    visits[map] = (visits[map] or 0) + 1
    return moves(map, ...)
end
local function flag() flags = flags + 1; return true end
local opts = {flag=flag, trainers=true, block={}}
local function measure(label, fn)
    W._stats, flags = {exp=0, costN=0, costT=0}, 0
    visits = {}
    local now = os.clock()
    local result = fn()
    local elapsed = os.clock() - now
    local total = 0
    for _, n in pairs(visits) do total = total + n end
    print(label, total, elapsed, W._stats.exp, W._stats.costN, W._stats.costT, flags)
    if label == "fish" then
        local maps, tiles = 0, 0
        for _, count in pairs(visits) do maps, tiles = maps + 1, tiles + count end
        print("flood and local moves", maps, tiles, "Route30", visits[s.map])
    end
    return result, W._stats.exp, total
end
print("case", "moves", "seconds", "expanded", "maps", "cost s", "flags")
local wall = os.time()
os.time = function() return wall end
local function plans(label, start, goal, trip, expected)
    epoch = label
    local function plan()
        local path = assert(W.route(start, goal, opts))
        if expected then assert(#path == expected, #path) end
        if trip then assert(W.route(s, start, opts)) end
        return path
    end
    measure(label .. " first", plan)
    measure(label .. " repeat", plan)
    wall = wall + 1801
    measure(label .. " 30min", plan)
end
local grass = {map=W.key_of("Route46"), x=7, y=25, face="Right"}
local talk = {map=s.map, tiles=W.talk_spots(s.map, 2, 28)}
plans("Joey46", grass, talk, true)
plans("Joey36", g, talk, true)
plans("walk185", {map=s.map,x=3,y=37,face="Left"}, {map=g.map,x=44,y=8}, false, 185)
plans("rotation", grass, g)
epoch = "a"
local function route()
    local path, cost = W.route(s, g, opts)
    assert(#path == 175 - s.x and math.abs(cost - (238.5 - s.x)) < 0.001)
    path[#path].x = -1
    return path
end
local _, cold = measure("cold", route)
s.x = 4
local _, near = measure("near", route)
local _, hot = measure("repeat", route)
epoch = "b"
local _, changed = measure("flags", route)
local function fish()
    return W.stand_spots(s.map, flag, {method="fish"}, nil, {from=s})
end
local spots = measure("fish", fish)
assert(#measure("cached", fish) == #spots)
assert(near < cold / 2 and hot == 0 and changed > near)

-- Replay play.field_access (home plus the player), with an Old Rod and
-- one outstanding grass species. Keep the destination deterministic.
local Hunt, Goals = require("data.hunt"), require("data.goals")
local data = require("data.battle_data")
Goals.setup(data, {})
Hunt.setup(W, {}, {}, Goals, {})
local dest = W.map(g.map).const
local section = {maps={dest}, fishMaps={W.map(s.map).const}, methods={walk=true, fish=true}}
local need = {species=data.wild_grass[dest].day[1][2], need=2}
Goals.rod = function() return "old" end
local home = {map=W.key_of(W.HOME.name), x=W.HOME.x, y=W.HOME.y}
local function hunt(label, start)
    local _, _, movesUsed = measure(label, function()
        Goals.has_water = function()
            return W.water_count(s.map, flag, {from={home,start}}) > 0
        end
        local spot = assert(Hunt.choose(section, {catch={need}}, "day"))
        assert(spot.map == dest and spot.method == "walk")
        local pair = assert(W.pace_pair(g.map, start, flag))
        local path = assert(W.route(start, {map=g.map,x=pair[1],y=pair[2]}, opts))
        assert(pair[1] == 45 and pair[2] == 4)
        assert(#path == (start.map == s.map and 188 or start.map == grass.map and 294 or 7))
    end)
    return movesUsed
end
W.load(require("data.world_data"))
local start = {map=s.map,x=3,y=37,face="Left"}
local restart = hunt("restart", start)
wall, epoch = wall + 1801, "rematch"
assert(hunt("Joey win", start) < restart / 2, "repeated field flood")
hunt("switch", grass)
need.need = 1
hunt("catch", g)
