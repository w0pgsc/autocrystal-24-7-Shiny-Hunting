package.path = "bot/modules/?.lua;bot/modules/data/?.lua;" .. package.path
local World = require "data.world"
local data = require "data.world_data"
World.load(data)
World.keep_moves = false      -- (a search is told by its tiles looked at: every one anew)
local now = os.time()
os.time = function() return now end
local epoch = 0
local function hash(addr, size, domain)
    assert(domain == "WRAM")
    assert(({[0x1A72]=256, [0x1857]=2})[addr] == size)
    return tostring(epoch)
end
memory = {}
local function fresh_flag()
    local flags = {}
    return function(name) return flags[name] == true end
end
local function route(start, goal, opts)
    opts.flag = fresh_flag()
    return World.route(start, goal, opts)
end
local Budget = require "data.frame_budget"
local notes, tick = 0, 0
AutocrystalProfiler = {
    wall = function() tick = tick + 1 return tick end,
    note = function() notes = notes + 1 end,
}
local home = {map = World.key_of(World.HOME.name), x = World.HOME.x, y = World.HOME.y}
Budget.quiet = true
route(home, home, {})
assert(notes == 0)
Budget.quiet = false
route(home, home, {})
assert(notes == 1)
AutocrystalProfiler = nil
local checks, blocked = 0, World.blocked
World.blocked = function(...)
    checks = checks + 1
    return blocked(...)
end
local pace_hits, route_hits, flipped = 0, 0, false
local function equal(a, b)
    if type(a) ~= "table" then assert(a == b, tostring(a) .. " differs from " .. tostring(b)); return end
    for k, v in pairs(a) do equal(v, b[k]) end
    for k in pairs(b) do assert(a[k] ~= nil) end
end

local calls, moves = 0, World.moves
World.moves = function(...)
    calls = calls + 1
    return moves(...)
end
local keys = {}
for key in pairs(data.maps) do keys[#keys + 1] = key end
table.sort(keys)
local count, adjacent, maps, found = 0, 0, 0, 0
for _, key in ipairs(keys) do
    local m = data.maps[key]
    memory.hash_region = nil
    local pair = World.pace_pair(key, nil, fresh_flag())
    memory.hash_region = hash
    local first = World.pace_pair(key, nil, fresh_flag())
    equal(pair, first)
    if first then found = found + 1; first[1] = -1 end
    local previous = checks
    equal(pair, World.pace_pair(key, nil, fresh_flag()))
    assert(checks == previous, "pace cache miss")
    pace_hits = pace_hits + 1
    maps = maps + 1
    local before = count
    for i = 0, m.w * m.h * 4 - 1 do
        local x, y = i % (2*m.w), i // (2*m.w)
        if World.coll(key, x, y) == 0 or World.GRASS[World.coll(key, x, y)] then
            local start = {map=key, x=x, y=y, face="Down"}
            local dx = count % 4 < 2 and 1 or 2
            local goal = {map=key, x=x+dx, y=y}
            if count % 3 == 0 then goal = {map=key, tiles={{x+dx,y}}} end
            local opts = {pacing=count%2 == 0, slack=0, limit=120}
            if count%5 == 0 then opts.block = {[key]={[x..","..(y+1)]=true}} end
            memory.hash_region = nil
            local path, cost = route(start, goal, opts)
            if path then
                memory.hash_region = hash
                local a, b = route(start, goal, opts)
                equal(path, a); equal(cost, b)
                a[1].dir = "changed"
                local n = calls
                if opts.block then opts.block = {[key]={[x..","..(y+1)]=true}} end
                local c, d = route(start, goal, opts)
                equal(path, c); equal(cost, d)
                -- (the next tile over is worked out each time, never kept)
                assert(calls == n or (dx == 1 and #path == 1), "cache miss")
                if route_hits == 0 then
                    now = now + 601
                    local expired, cost_after = route(start, goal, opts)
                    equal(path, expired); equal(cost, cost_after)
                    assert(calls > n, "route did not expire")
                    n = calls
                end
                route_hits = route_hits + 1
                if not flipped and goal.x and dx == 1 then
                    local old = World.SCENE_IF[m.name]
                    local open = true
                    World.SCENE_IF[m.name] = {[goal.x..","..y] = function() return open end}
                    table.insert(m.coords, {goal.x, y})
                    local opts = {limit=5000}
                    local allowed = assert(route(start, goal, opts))
                    open = false
                    local denied, reason = route(start, goal, opts)
                    memory.hash_region = nil
                    local plain, why = route(start, goal, opts)
                    equal(plain, denied); equal(why, reason)
                    assert(allowed and not denied, "stale scene gate")
                    memory.hash_region = hash
                    table.remove(m.coords)
                    World.SCENE_IF[m.name] = old
                    flipped = true
                end
                epoch = epoch + 1
                route(start, goal, opts)
                assert(calls > n, "stale route")
                count = count + 1
                if dx == 1 then adjacent = adjacent + 1 end
                if count - before >= 4 then break end
            end
        end
    end
    if count >= 400 and found >= 10 then break end
end
assert(flipped)
print(("%d route hits, %d pace hits, scene flip passed"):format(route_hits, pace_hits))
assert(count >= 300 and found > 0)
print(("%d routes (%d adjacent), %d pace checks (%d pairs) across %d maps passed"):format(count, adjacent, maps, found, maps))

memory.hash_region = nil
local expected = {}
for _, key in ipairs(keys) do expected[key] = World.reachable(key, fresh_flag()) end
local home = World.key_of(World.HOME.name)
assert(#keys >= 30 and next(expected[home]))
memory.hash_region = hash
local before = calls
equal(expected[home], World.reachable(home, fresh_flag()))
assert(calls > before, "missing initial stamped flood")
now = now + 1801
before = calls
equal(expected[home], World.reachable(home, fresh_flag()))
for _, key in ipairs(keys) do equal(expected[key], World.reachable(key, fresh_flag())) end
assert(calls == before, "flood cache miss")
epoch = epoch + 1
equal(expected[home], World.reachable(home, fresh_flag()))
assert(calls == before, "unrelated stamp repeated flood")
print(("Reachable sets across %d maps, flood hit and stamp change passed"):format(#keys))

local origin = {map=home, x=World.HOME.x, y=World.HOME.y}
local nearby, isolated = {}, nil
for _, key in ipairs(keys) do
    local m = data.maps[key]
    for i = 0, m.w * m.h * 4 - 1 do
        local x, y = i % (2*m.w), i // (2*m.w)
        if World.coll(key, x, y) == 0 then
            local k, sx, sy = World.settle(key, x, y)
            if k == key and sx == x and sy == y then
                if expected[key][x..","..y] then
                    if key ~= home or x ~= origin.x or y ~= origin.y then
                        nearby[#nearby+1] = {map=key, x=x, y=y}
                    end
                elseif not isolated then
                    isolated = {map=key, x=x, y=y}
                end
            end
        end
        if #nearby >= 2 and isolated then break end
    end
    if #nearby >= 2 and isolated then break end
end
assert(nearby[2] and isolated)

-- Count actual flood calls without adding instrumentation to World.
local function upvalue(fn, wanted)
    for i = 1, math.huge do
        local name, value = debug.getupvalue(fn, i)
        assert(name, wanted)
        if name == wanted then return value, i end
    end
end
local cached = upvalue(World.reachable, "cached_flood")
local flood, index = upvalue(cached, "flood")
local floods = 0
debug.setupvalue(cached, index, function(...)
    floods = floods + 1
    return flood(...)
end)

local function compare(second, want)
    local opts = {from={origin, second}}
    memory.hash_region = nil
    local plain = {}
    for _, key in ipairs(keys) do plain[key] = World.reachable(key, fresh_flag(), opts) end
    memory.hash_region = hash
    local n = floods
    for _, key in ipairs(keys) do equal(plain[key], World.reachable(key, fresh_flag(), opts)) end
    assert(floods - n == want, "unexpected stamped flood count")
    return plain
end
epoch = epoch + 1
compare(nearby[1], 0)
compare(nearby[2], 0)
local combined = compare(isolated, 1)
assert(combined[isolated.map][isolated.x..","..isolated.y])
equal(expected[isolated.map], World.reachable(isolated.map, fresh_flag()))
epoch = epoch + 1
local changed = floods
World.reachable(home, function() return true end)
assert(floods == changed + 1, "changed obstacle flags must invalidate flood")
epoch = epoch + 1
debug.setupvalue(cached, index, flood)
print(("Multi-start flood counts and unions across %d maps passed"):format(#keys))

local first = {from={origin, nearby[1]}, surf=true, cut=true}
local second = {from={origin, nearby[2]}, surf=true, cut=true}
local tested, pond = 0, nil
for _, key in ipairs(keys) do
    local m = data.maps[key]
    local water, tree = false, false
    for i = 0, m.w * m.h * 4 - 1 do
        local c = World.coll(key, i % (2*m.w), i // (2*m.w))
        if World.fishable(c) then water = true end
        if World.HEADBUTT_TREE[c] then tree = true end
    end
    if water or tree then
        memory.hash_region = nil
        local fish = World.stand_spots(key, fresh_flag(), {method="fish"}, nil, first)
        local trees = World.stand_spots(key, fresh_flag(), {method="headbutt", tid=123}, nil, first)
        local count = World.water_count(key, fresh_flag(), first)
        if count > 0 then pond = key end
        memory.hash_region = hash
        local list = World.stand_spots(key, fresh_flag(), {method="fish"}, nil, first)
        equal(fish, list)
        if list[1] then list[1].x = -1 end
        equal(trees, World.stand_spots(key, fresh_flag(), {method="headbutt", tid=123}, nil, first))
        now = now + 601
        local n = checks
        equal(fish, World.stand_spots(key, fresh_flag(), {method="fish"}, nil, second))
        equal(trees, World.stand_spots(key, fresh_flag(), {method="headbutt", tid=123}, nil, second))
        equal(count, World.water_count(key, fresh_flag(), second))
        assert(checks == n, "stand spot cache miss")
        tested = tested + 1
    end
end
assert(tested >= 30 and pond)
local count = World.water_count(pond, fresh_flag(), first)
epoch = epoch + 1
World.reachable(pond, fresh_flag(), first)
local n = checks
equal(count, World.water_count(pond, fresh_flag(), first))
assert(checks > n, "stale water count")
print(("Stand spots, water counts and hits across %d maps, stamp change passed"):format(tested))
