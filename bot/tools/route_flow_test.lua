-- Run from the repository root with Lua 5.4.
-- A trip planned ahead from one tile of a map must be there at once - no
-- search - from every tile near it, by the map's flow to the trip's exit:
-- a legal way, as cheap as a local search to that exit, never cheaper than
-- a fresh search from that tile. Trips with no way: no second search from
-- a tile walked to from the first. A way planned facing one way serves the
-- others.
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
local World = require("data.world")
World.load(require("data.world_data"))
World.keep_moves = false      -- (a search is told by its tiles looked at: every one anew)
local Budget = require("data.frame_budget")
local epoch = "a"
memory = {hash_region = function() return epoch end}
local function flag() return false end
local calls, moves = 0, World.moves
World.moves = function(...)
    calls = calls + 1
    return moves(...)
end
-- As a background plan would: inside a coroutine that is Budget.worker.
local function planned(fn, ...)
    local args = table.pack(...)
    local co = coroutine.create(function() return fn(table.unpack(args, 1, args.n)) end)
    Budget.worker = co
    local r = table.pack(coroutine.resume(co))
    Budget.worker = nil
    assert(r[1], r[2])
    assert(coroutine.status(co) == "dead")
    return table.unpack(r, 2, r.n)
end
local function cost_of(path, face)
    local cost, dir = 0, face
    for _, mv in ipairs(path) do
        cost = cost + mv.cost + ((dir and dir ~= mv.dir) and World.COST.turn or 0)
        dir = mv.dir
    end
    return cost
end
-- Every move one the game's rules give from where the last one ended.
local function legal(start, path, goal, opts)
    local at = {map = start.map, x = start.x, y = start.y}
    local costs = {}
    local function costsOf(k)
        if not costs[k] then costs[k] = {World.blocked(k, flag), {}} end
        return costs[k][1], costs[k][2]
    end
    local ro = {flag = flag, trainers = opts.trainers, surf = false, cut = false}
    for i, mv in ipairs(path) do
        local found = false
        for _, m in ipairs(moves(at.map, at.x, at.y, costsOf, ro)) do
            if m.dir == mv.dir and m.map == mv.map and m.x == mv.x and m.y == mv.y and m.kind == mv.kind then found = true end
        end
        assert(found, string.format("move %d of %d isn't one from %s %d,%d", i, #path, at.map, at.x, at.y))
        at = {map = mv.map, x = mv.x, y = mv.y}
    end
    assert(at.map == goal.map)
    local ok = false
    for _, t in ipairs(goal.tiles or {{goal.x, goal.y}}) do if t[1] == at.x and t[2] == at.y then ok = true end end
    assert(ok, "the way doesn't end on the goal")
end
local function key(name) return assert(World.key_of(name), name) end
-- (the spots as the hunt finds them: where the walk there gets in)
local home = {map = key("VioletCity"), x = 27, y = 21, face = "Up"}
local nurse = {map = key("VioletPokecenter1F"), tiles = World.talk_spots(key("VioletPokecenter1F"), 3, 1)}
local cherrygrove = {map = key("CherrygrovePokecenter1F"), tiles = World.talk_spots(key("CherrygrovePokecenter1F"), 3, 1)}
local joey = {map = key("Route30"), tiles = World.talk_spots(key("Route30"), 2, 28)}
local cases = {
    {"DarkCaveVioletEntrance", nurse, {flag = flag, block = {}}},
    {"DarkCaveVioletEntrance", joey, {flag = flag, trainers = true, block = {}}},
    {"Route46", joey, {flag = flag, block = {}}},
    {"Route46", cherrygrove, {flag = flag, slack = 1, limit = 60000, block = {}}},
    {"SproutTower2F", nurse, {flag = flag, block = {}}},
    {"Route31", nurse, {flag = flag, block = {}}},
    {"Route30", {map = key("Route46"), x = 7, y = 25}, {flag = flag, block = {}}},
}
local spliced, exact, worst = 0, 0, 0
for n, case in ipairs(cases) do
    local map, goal, opts = key(case[1]), case[2], case[3]
    epoch = "plan" .. n
    local pair = assert(World.pace_pair(map, home, flag), case[1])
    local anchor = {map = map, x = pair[1], y = pair[2], face = "Down"}
    local path, cost = planned(World.route, anchor, goal, opts)
    assert(path, case[1] .. ": " .. tostring(cost))
    legal(anchor, path, goal, opts)
    assert(math.abs(cost - cost_of(path, "Down")) < 1e-6)
    -- (the same again, facing another way: there without a search)
    calls = 0
    local turned = assert(World.route({map = map, x = anchor.x, y = anchor.y, face = "Left"}, goal, opts))
    assert(calls == 0 and #turned == #path, "a way planned facing down must serve facing left")
    -- Every tile the pacing can reach from the spot: grass and cave floor
    -- within 9 steps either way.
    local tiles = {}
    for dy = -9, 9 do
        for dx = -9, 9 do
            local x, y = anchor.x + dx, anchor.y + dy
            local c = World.coll(map, x, y)
            if c and (World.GRASS[c] or c == 0) and not (dx == 0 and dy == 0) then
                tiles[#tiles + 1] = {map = map, x = x, y = y, face = ({"Up", "Down", "Left", "Right"})[(x + y) % 4 + 1]}
            end
        end
    end
    assert(#tiles >= 6, case[1] .. ": too few tiles near the spot")
    local checked = 0
    for i, s in ipairs(tiles) do
        if i % 3 == n % 3 then      -- (a third of them: enough, and quick)
            calls = 0
            local way, c = World.route(s, goal, opts)
            if way and calls == 0 then
                spliced = spliced + 1
                legal(s, way, goal, opts)
                assert(math.abs(c - cost_of(way, s.face)) < 1e-6)
                -- (a fresh search from that tile: another story state, no plans kept)
                local keep = epoch
                epoch = keep .. "fresh" .. i
                local best, bestCost = World.route(s, goal, opts)
                epoch = keep
                assert(best, "a fresh search found no way where the flow did")
                -- (a search for one of several goal tiles heads for the first
                -- of them: its way can be a step or two over the best)
                assert(c >= bestCost - 4, string.format("%s %d,%d: the flow's way (%.2f) is cheaper than a search's (%.2f)", case[1], s.x, s.y, c, bestCost))
                if c - bestCost < 1e-6 then exact = exact + 1 end
                if DEBUG and c - bestCost >= 1e-6 then
                    local function leave(p) local last = s; for _, mv in ipairs(p) do if mv.map ~= map then return last.x .. "," .. last.y .. " " .. mv.dir end; last = mv end end
                    print(string.format("  %s %d,%d %s: flow %.2f (%d steps, out at %s) vs search %.2f (%d steps, out at %s)", case[1], s.x, s.y, s.face, c, #way, leave(way), bestCost, #best, leave(best)))
                end
                worst = math.max(worst, c - bestCost)
                checked = checked + 1
            else
                -- (no way to the exit on this map from there - a tile across a wall: a search of its own)
                assert(calls > 0)
            end
        end
    end
    assert(checked >= 2, case[1] .. ": no tile near the spot used the plan")
    print(string.format("%-24s %3d steps planned, %d tiles near checked", case[1], #path, checked))
end
print(string.format("%d trips taken from the flow without a search, %d as cheap as a fresh search, the worst %.2f over", spliced, exact, worst))
-- (not all: a gate with two doors side by side - Route 46's - is left by
-- the one the plan took, a step further from half the tiles)
assert(spliced >= 150 and exact >= spliced * 0.6 and worst <= 2)

-- No way: planned once, known from every tile walked to from there.
epoch = "none"
local cave = key("DarkCaveVioletEntrance")
local pair = assert(World.pace_pair(cave, home, flag))
local from = {map = cave, x = pair[1], y = pair[2], face = "Down"}
-- (Blackthorn's Center from the Violet side of Dark Cave: the cave's other
-- half is across water and rocks)
local far = {map = key("BlackthornPokecenter1F"), tiles = World.talk_spots(key("BlackthornPokecenter1F"), 3, 1)}
local opts = {flag = flag, slack = 1, limit = 60000, block = {}}
local none, why = planned(World.route, from, far, opts)
assert(not none, "expected no way to Blackthorn before Surf")
calls = 0
local again, whyAgain = World.route({map = cave, x = pair[3], y = pair[4], face = "Up"}, far, opts)
assert(not again and whyAgain == why and calls == 0, "no way from the spot: no second search from the tile beside it")
-- (the story moved on: looked for again)
epoch = "none2"
World.route({map = cave, x = pair[3], y = pair[4], face = "Up"}, far, opts)
assert(calls > 0)

-- Two ways out known for one trip and room for one flow only: making the
-- second one's pushes the first one's out while it's the best so far - the
-- way must still be there.
do
    epoch = "evict"
    World.load(require("data.world_data"))      -- (no flows from the trips above)
    local kept, near, map = World.FLOWS, World.LEG_NEAR, key("Route46")
    World.FLOWS = 1
    local goal, o = {map = key("CherrygroveCity"), x = 29, y = 4}, {flag = flag, block = {}}
    local tiles, seen = {}, {}
    local m = World.map(map)
    for y = 0, m.h * 2 - 1 do for x = 0, m.w * 2 - 1 do
        local c = World.coll(map, x, y)
        if c == 0 or World.GRASS[c or -1] then tiles[#tiles + 1] = {map = map, x = x, y = y, face = "Down"} end
    end end
    local function out_of(path) for i, mv in ipairs(path) do if mv.map ~= map then return path[i - 1] and (path[i - 1].x .. "," .. path[i - 1].y) end end end
    local n, ways = 0, 0
    for i = 1, #tiles, 5 do
        -- (a fresh search from each: every way out it takes is a leg of its own)
        World.LEG_NEAR, World.FLOWS = 0, 1
        local path = planned(World.route, tiles[i], goal, o)
        local x = path and out_of(path)
        if x and not seen[x] then seen[x] = true; ways = ways + 1 end
    end
    World.LEG_NEAR = 200
    assert(ways >= 2, "only one way out of Route 46")
    for i = 3, #tiles, 7 do
        local path = planned(World.route, tiles[i], goal, o)
        if path then n = n + 1; legal(tiles[i], path, goal, o) end
    end
    assert(n > 5)
    World.FLOWS, World.LEG_NEAR = kept, near
end
print("route_flow_test passed")
