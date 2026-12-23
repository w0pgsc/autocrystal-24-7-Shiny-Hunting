-- Run with replay/run_lua.ps1 from the repo root (no emulator).
-- A route's meadows: one for a whole stay, another for the next, the
-- same for everyone who asks meanwhile; the Discord card's nickname rows stay
-- inside the box; hunting refills a sleep move that isn't full.
package.path = "bot/modules/?.lua;" .. package.path
package.loaded["data.paths"] = {log_path = function(name) return "mock-log:" .. tostring(name) end}
do
    local open = io.open
    io.open = function(path, ...)
        if type(path) ~= "string" or path:sub(1, 9) ~= "mock-log:" then return open(path, ...) end
        return {seek = function() return 0 end, close = function() end, write = function() end,
            read = function() return nil end, lines = function() return function() return nil end end}
    end
end
memory = {hash_region = function() return "a" end}
local World = require("data.world")
World.load(require("data.world_data"))
local Hunt = require("data.hunt")
Hunt.setup(World, {}, {}, require("data.goals"), {}, function() end)
local function flag() return false end
math.randomseed(7)
local START = {map = World.key_of("CherrygroveCity"), x = 17, y = 7, face = "Up"}
-- (these from their own first grass: no story flag is set here, the ways there are shut)
local function on(name) local p = World.pace_pair(World.key_of(name), nil, flag); return p and {map = World.key_of(name), x = p[1], y = p[2], face = "Down"} end
local FROM = {Route31 = on("Route31"), Route36 = on("Route36"), Route46 = on("Route46")}
for _, name in ipairs({"Route29", "Route30", "Route31", "Route36", "Route46"}) do
    local key, a = World.key_of(name), FROM[name] or START
    local all, picked, n = Hunt.patches(key, flag), {}, 0
    local sizes = {}
    for i, p in ipairs(all) do sizes[i] = #p.list end
    local t0 = os.clock()
    Hunt.patch_now, Hunt.patch_last = {}, {}
    local from, prev = a, nil
    for round = 1, 30 do
        local pair = assert(Hunt.ground_pair(key, from, flag), name .. ": no pair")
        for k = 1, 2 do assert(World.GRASS[World.coll(key, pair[k * 2 - 1], pair[k * 2])], name .. ": not on grass") end
        local which
        for i, p in ipairs(all) do if p.tiles[pair[1] .. "," .. pair[2]] then which = i end end
        if which and not picked[which] then n = n + 1 end
        if which then picked[which] = (picked[which] or 0) + 1 end
        if Hunt.patch_now[key] then
            local again = Hunt.ground_pair(key, from, flag)
            assert(again[1] == pair[1] and again[2] == pair[2], name .. ": two answers for one stay")
        end
        from = {map = key, x = pair[1], y = pair[2], face = "Down"}
        local had = Hunt.patch_now[key] ~= nil
        assert(not Hunt.patch_done(key, key, 0, "day"))
        assert(not Hunt.patch_done(key, key, 8 * 3600 - 1, "day"), name .. ": switched within a stay")
        if round % 2 == 0 then      -- the night on the same route
            assert(Hunt.patch_done(key, key, 8 * 3600, "nite") == had, name .. ": no new meadow for the night")
        else                        -- the hunt went elsewhere in between
            assert(not Hunt.patch_done("elsewhere", "elsewhere", 8 * 3600, "nite"))
        end
        assert(not Hunt.patch_now[key], name .. ": the stay didn't end")
        if name ~= "Route36" and #all > 1 and prev and which then assert(which ~= prev, name .. ": the same meadow twice in a row") end
        prev = which
    end
    local c = {}
    for i in ipairs(all) do c[i] = string.format("%d tiles x%d", sizes[i], picked[i] or 0) end
    print(string.format("%s: %d meadows (%s), %.0f ms a pick", name, #all, table.concat(c, ", "), (os.clock() - t0) * 1000 / 30))
end
do  -- there two minutes before 6 PM: that meadow stays for the night; one picked ahead isn't forgotten
    local key = World.key_of("Route30")
    Hunt.patch_now, Hunt.patch_last = {}, {}
    assert(Hunt.ground_pair(key, START, flag))
    local first = Hunt.patch_now[key]
    assert(first and not Hunt.patch_done("elsewhere", "elsewhere", 0, "day") and Hunt.patch_now[key] == first)
    assert(not Hunt.patch_done(key, key, 0, "day") and not Hunt.patch_done(key, key, 120, "nite"))
    assert(not Hunt.patch_done(key, key, 9 * 3600, "nite") and Hunt.patch_now[key] == first)
    assert(Hunt.patch_done(key, key, 10 * 3600, "morn"))
end
assert(#Hunt.patches(World.key_of("DarkCaveVioletEntrance"), flag) == 0, "a cave has no meadows")

local Card = require("data.discord_shiny")
local info = {name = "Dunsparce", species = 206, level = 4, atk = 10, def = 10, spe = 10, spc = 10, kind = "shiny", place = "Dark Cave", time = "MORN", met = 41}
local function widest(t)
    local w = 0
    for l in (Card.info_box(t):gsub("\27%[[%d;]*m", "")):gmatch("[^\n]+") do w = math.max(w, utf8.len(l)) end
    return w
end
local plain = widest(info)
for _, who in ipairs({"@w0pgsc", "@" .. string.rep("w", 30), "@" .. string.rep("ü", 30)}) do
    info.nickname, info.namer = "Mmmmmmmmmm", who
    assert(widest(info) == plain, "the nickname widens the card")
end
info.namer = "@w0pgsc"
print((Card.info_box(info):gsub("\27%[[%d;]*m", "")))

local Fighter = require("data.fighter")
Fighter.setup(require("data.battle_data"), {})
local function mon(pp) return {species = 12, hp = 40, maxhp = 40, moves = {{79, pp}, {93, 25}}} end
for _, r in ipairs({{15, false}, {14, true}}) do
    Fighter.party_mons = function() return {mon(r[1])} end
    local why, near = Fighter.pp_trouble(true)
    assert((why ~= nil) == r[2], "hunting with " .. r[1] .. " PP: " .. tostring(why))
    if why then assert(near); print(why) end
    assert(not Fighter.pp_trouble(), "not hunting: only under half")
end

-- Dark Cave by day waits for the routes, not in the morning, and is back
-- once only its own are left.
do
    local sec, G = require("data.sections")[1], require("data.goals")
    G.setup(require("data.battle_data"), {})
    local function at(need, time)
        local pl = {catch = {}}
        for sp, n in pairs(need) do pl.catch[#pl.catch + 1] = {species = sp, need = n} end
        local h = {}
        for _, e in ipairs((Hunt.score_spots(sec, pl))) do if e.time == time then h[e.map] = e.weight end end
        return h
    end
    local full = {}
    for _, c in ipairs(G.plan(sec, {}, {}).catch) do if c.need > 0 then full[c.species] = c.need end end
    local d = at(full, "day")
    for m, h in pairs(d) do print(string.format("launch day: %-28s %.0f%%", m, h / 8 * 100)) end
    assert((d.DARK_CAVE_VIOLET_ENTRANCE or 0) == 0 and d.ROUTE_29 > 0 and d.ROUTE_31 > 0)
    assert(at(full, "morn").DARK_CAVE_VIOLET_ENTRANCE > 2)
    -- !locationodds: the launch plan's own numbers, 200 letters at most
    do
        local pl = {catch = {}}
        for sp, n in pairs(full) do pl.catch[#pl.catch + 1] = {species = sp, need = n} end
        local scored, Chat, was = Hunt.score_spots(sec, pl), require("data.chat"), package.loaded["data.hunt"]
        package.loaded["data.hunt"] = Hunt
        local W = require("data.world")
        local function name(c)
            for _, m in pairs(W.data.maps) do if (m.const or m.name:gsub("(%l)(%u)", "%1_%2"):gsub("(%a)(%d)", "%1_%2"):upper()) == c then return m.name end end
            return c
        end
        for _, t in ipairs({"morn", "day", "nite"}) do
            Hunt.location_odds = Hunt.odds_view(scored, t, {}, name)
            local text = Chat.INFO.locationodds({})
            print("!locationodds -> " .. text)
            assert(#text <= 200 and text:find("%", 1, true) and not text:find("_"), text)
            local sum = 0
            for _, x in ipairs(Hunt.location_odds.list) do sum = sum + x.share end
            assert(math.abs(sum - 1) < 1e-6)
        end
        Hunt.location_odds.at = 0
        assert(Chat.INFO.locationodds({}):find("isn't hunting"))
        Hunt.location_odds = nil
        assert(Chat.INFO.locationodds({}):find("isn't hunting") and Chat.INFO.commands():find("!locationodds"))
        assert(Chat.INFO.commands():find("!discord") and #Chat.INFO.commands() <= 200)
        assert(Chat.INFO.discord():find("https://discord.gg/xmR8YGtyCh", 1, true))
        local stWas = package.loaded["data.game_state"]
        for _, c in ipairs({{14, 35, "It's 2:35 PM in the game (day). Night starts at 6 PM, in 3h 25min."}, {0, 5, "It's 12:05 AM in the game (night). Morning starts at 4 AM, in 3h 55min."},
            {18, 0, "It's 6:00 PM in the game (night). Morning starts at 4 AM, in 10h."}, {4, 0, "It's 4:00 AM in the game (morning). Day starts at 10 AM, in 6h."},
            {9, 59, "It's 9:59 AM in the game (morning). Day starts at 10 AM, in 1min."}, {12, 0, "It's 12:00 PM in the game (day). Night starts at 6 PM, in 6h."}}) do
            package.loaded["data.game_state"] = {clock = function() return 0, c[1], c[2] end}
            local text = Chat.INFO.time({})
            assert(text == c[3], text)
        end
        package.loaded["data.game_state"] = stWas
        -- !eta: from linux/eta.lua's file; none yet
        do
            local realOpen, text = io.open, nil
            io.open = function(path, mode)
                if tostring(path):find("eta.txt", 1, true) then return text and {read = function() return text end, close = function() end} or nil end
                return realOpen(path, mode)
            end
            Chat.setup({file = "x/chat_inbox.tsv", every = 1})
            assert(Chat.INFO.eta({}):find("Still working"))
            text = "Before Falkner|10=2\nBefore Falkner|964.2167|3227.4\n"
            print("!eta -> " .. Chat.INFO.eta({}))
assert(Chat.INFO.eta({}):find("^ETA for this phase %(before Falkner%): 964 days 5 hours 12 minutes, around %a+ %d%d%d%d%. Whole challenge: 4,191 days 14 hours 48 minutes%. With average luck%.$"), Chat.INFO.eta({}))
            text = "Before Bugsy|\nBefore Bugsy|1.0424|100\n"
            print("!eta -> " .. Chat.INFO.eta({}))
            io.open = realOpen
        end
        print("!commands -> " .. Chat.INFO.commands())
        package.loaded["data.hunt"] = was
    end
    assert(at({[206] = 1, [216] = 2, [41] = 1}, "day").DARK_CAVE_VIOLET_ENTRANCE > 7)
end
-- The spot owed the most: the launch plan's days (no minimum), the clock
-- running a round a minute, 8 hours a stay.
local file, real = nil, io.open
io.open = function(path, mode)
    if path ~= "spot_hours.txt" then return real(path, mode) end
    if mode == "w" then file = ""; return {write = function(_, s) file = file .. s end, close = function() end} end
    if not file then return nil end
    return {lines = function() return file:gmatch("[^\n]+") end, close = function() end}
end
Hunt.ROLL_FILE, Hunt.owed, Hunt.hoursTick = "spot.txt", nil, nil
local clock = 1000
local function hunt(shares, stays)
    local now, total, got, order = {}, 0, {}, {}
    for id, w in pairs(shares) do now[#now + 1] = {{id = id}, w}; total = total + w end
    table.sort(now, function(a, b) return a[2] > b[2] end)
    Hunt.shares.day = {}
    for _, x in ipairs(now) do Hunt.shares.day[x[1].id] = x[2] / total end
    for i = 1, stays do
        local id = Hunt.furthest_behind(now, total, Hunt.owed_at("day")).id
        got[id], order[i] = (got[id] or 0) + 1, id
        Hunt.count_hours("day", id, clock)
        for _ = 1, 480 do clock = clock + 60; Hunt.count_hours("day", id, clock) end
        clock = clock + 16 * 3600       -- (morning and night)
    end
    for _, x in ipairs(now) do
        local id = x[1].id
        print(string.format("%-10s planned %4.1f%%  got %4.1f%%", id, 100 * x[2] / total, 100 * (got[id] or 0) / stays))
        assert(math.abs((got[id] or 0) / stays - x[2] / total) < 0.02, id .. ": off the plan")
    end
    return order
end
local launch = {DARK_CAVE = 40.5, ROUTE_30 = 29.6, ROUTE_36 = 13.7, ROUTE_31 = 10, ROUTE_29 = 4.9, RUINS = 1.3}
print("first 14 days: " .. table.concat(hunt(launch, 300), " ", 1, 14))
-- a catch changes the plan: Dark Cave out, Route 31 up - no weeks on end of Route 31
local order, run, longest = hunt({ROUTE_31 = 46, ROUTE_36 = 25, ROUTE_30 = 19, ROUTE_29 = 8, RUINS = 2}, 200), 0, 0
for i, id in ipairs(order) do run = id == order[i - 1] and run + 1 or 1; longest = math.max(longest, run) end
print("most days in a row at one spot: " .. longest)
assert(longest <= 4)
-- a restart reads it back; a long gap isn't counted; the cap holds
local was = Hunt.owed_at("day").ROUTE_31
Hunt.owed = nil
assert(math.abs(Hunt.owed_at("day").ROUTE_31 - was) < 0.1, "not read back")
Hunt.count_hours("day", "ROUTE_31", clock); Hunt.count_hours("day", "ROUTE_31", clock + 90000)
assert(math.abs(Hunt.owed_at("day").ROUTE_31 - was) < 0.1, "a gap counted")
for t = 0, 200 * 3600, 600 do Hunt.count_hours("day", "ROUTE_30", clock + 100000 + t) end
for id, o in pairs(Hunt.owed_at("day")) do assert(math.abs(o) <= Hunt.HOURS_CAP, id) end
Hunt.ROLL_FILE = nil
print("OK")
