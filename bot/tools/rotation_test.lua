package.path = "bot/modules/?.lua;bot/modules/data/?.lua;" .. package.path
local Hunt = require "data.hunt"
local Items = require "data.items"
local Warmup = require "data.warmup"
local Sweet = require "data.sweet_spot"
local function reject() error("unexpected side effect") end
math.random, joypad = reject, {set = reject}
local now, hour, minute = "NITE", 3, 54
local here = {map = "a", x = 1, y = 2}
local state = {
    where = function() return here end, facing = function() return "Up" end,
    clock = function() return 2, hour, minute end,
    time_of_day = function() return now end,
    flag_checker = function() return function() return false end end,
}
local maps = {a = {const = "A"}, b = {const = "B",
    objs = {{4, 5, [9] = "gift"}}, gifts = {{"gift", {"TM_TEST"}, "GOT", "MORN", "TUESDAY"}}}}
local routes, pairsFound, scores = 0, 0, 0
local world = {
    data = {maps = maps, flags = {}}, map = function(k) return maps[k] end,
    map_distances = function() return {a = 0, b = 1} end,
    talk_spots = function() return {{3, 5}} end,
    route = function(start, goal, opts)
        -- (planned ahead from the spot's own tile; the live trip from where it stands)
        assert(start.x == 1 and start.y == 2 and goal.map == "b" and not opts.limit)
        routes = routes + 1
        return nil, "no way there"
    end,
    pace_pair = function(key, start, flag, near, opts)
        assert(key == "b" and start.y == 2 and opts.water)
        pairsFound = pairsFound + 1
        return {1, 2, 1, 3}
    end,
}
Items.setup(world, state, {}, {}, {}, reject)
local walks, leads = 0, 0
Hunt.setup(world, state, {warm_walk=function(start, goal)
    assert(start.map == "a" and goal.map == "b" and goal.x == 1 and goal.y == 2)
    walks = walks + 1
end}, {}, {}, reject)
Hunt.warm_lead = function() leads = leads + 1 end
Hunt.rotation_items = Items
local mon = {species = 1, level = 3, moves = {1}, dvs = {12, 34}}
local main, targets = {}, {{species = 1, low = 2, high = 3}}
local data = {species = {{{50,50,50,50,50,50}, 1, 1}}, learn = {}}
local fighter = {
    weaken_move = function() scores = scores + 1 return 1, 1 end,
    expected = function() return 2 end,
}
Sweet.setup(data, fighter)
local function score() return table.pack(Sweet.second_score(mon, main, targets)) end
local cold = score()
Sweet.setup(data, fighter)
local warmed
Hunt.warm_second = function(i) if i == 1 then warmed = score() end end
local spot = {map = "B", method = "surf"}
local function snapshot(value)
    if type(value) ~= "table" then return tostring(value) end
    local entries = {}
    for k, v in pairs(value) do entries[#entries + 1] = tostring(k) .. "=" .. snapshot(v) end
    table.sort(entries)
    return "{" .. table.concat(entries, ",") .. "}"
end
local inputs = {maps, here, spot, mon, main, targets, data}
local original = snapshot(inputs)
-- The spot's own tile, while it hunts there: where its trips are planned from.
local function anchor() return here.map == "a" and {map = "a", x = 1, y = 2} or nil end
-- The way to the next spot - its tiles, the walk, a TM on the way - is
-- planned as soon as the spot is known, hours before the change; who leads
-- and the second catcher's score only in its last minutes.
Hunt.prepare_rotation("nite", {map = "A"}, spot, nil, anchor)
for i = 1, 20 do Warmup.step() end
assert(not Warmup.pending() and walks == 1 and pairsFound == 1 and routes == 1)
assert(leads == 0 and not warmed)
minute = 55
assert(Warmup.pending())
for i = 1, 20 do Warmup.step() end
assert(snapshot(inputs) == original and walks == 1 and leads == 1 and warmed)
assert(not Warmup.pending() and pairsFound == 1 and routes == 1)
for _, job in pairs(Warmup.stats.jobs) do assert(job.failures == 0) end
assert(#Items.tms_left(state.flag_checker()) == 0)
hour, minute, now = 4, 0, "MORN"
assert(not Warmup.pending())
assert(not Items.tm_trip({say = reject}) and routes == 2, "warm-up skipped the live TM")
local n = scores
local live = score()
assert(scores == n and cold.n == 3)
for i = 1, 3 do assert(cold[i] == warmed[i] and live[i] == cold[i]) end
assert(next(main) == nil and mon.level == 3 and mon.moves[1] == 1 and mon.dvs[1] == 12)
assert(spot.method == "surf" and here.x == 1 and targets[1].low == 2)
fighter.badgeTypes = {}
score()
assert(scores > n)
main["1:2"], main["1:3"] = true, true
assert(score()[1] == nil)
for _, t in ipairs({{"MORN", 9}, {"DAY", 17}}) do
    now, hour, minute = t[1], t[2], 54
    Hunt.prepare_rotation(now:lower(), {map = "A"}, spot, nil, anchor)
    assert(Warmup.pending())
    for i = 1, 20 do Warmup.step() end
    assert(not Warmup.pending())
    minute = 59
    assert(Warmup.pending())
    hour, minute = hour + 1, 0
    assert(not Warmup.pending())
end
-- (no spot of its own - a fishing round, the spare time: nothing to plan from)
now, hour, minute = "DAY", 12, 0
Hunt.prepare_rotation("day", {map = "A"}, spot, nil, function() return nil end)
assert(not Warmup.pending())

local fields = {}
Hunt.warm_field = function(map, what)
    assert(map == "B")
    fields[#fields + 1] = what
end
now, hour, minute = "DAY", 17, 58
for _, method in ipairs({"fish", "headbutt"}) do
    Hunt.prepare_rotation("day", {map = "A"}, {map = "B", method = method}, nil, anchor)
    here.map = "b"
    for i = 1, 10 do Warmup.step() end
    assert(not Warmup.pending())
    here.map = "a"
    assert(Warmup.pending())
    for i = 1, 10 do Warmup.step() end
end
assert(table.concat(fields, ",") == "water,trees")
for _, job in pairs(Warmup.stats.jobs) do assert(job.failures == 0) end

local World = require "data.world"
World.load(require "data.world_data")
local home = {map = World.key_of(World.HOME.name), x = World.HOME.x, y = World.HOME.y}
local epoch, calls, seconds = 0, 0, 0
memory = {hash_region = function() return tostring(epoch) end}
os.time = function() return seconds end
World.moves = function() calls = calls + 1 return {} end
local function failed()
    local path, reason = World.route(home, {map = home.map, tiles = {{home.x + 2, home.y}}},
        {flag = state.flag_checker()})
    assert(not path and reason == "no way there")
end
failed()
n = calls
seconds = 10801
failed()
assert(n > 0 and calls == n)
epoch = 1
failed()
assert(calls > n)
print("rotation_test passed")
