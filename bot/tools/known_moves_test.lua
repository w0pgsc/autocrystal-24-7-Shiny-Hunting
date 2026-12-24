-- known_moves_test.lua - routes with each tile's moves kept (world.lua known_moves) against
-- every tile looked at anew: the same way, step by step, and the same cost,
-- while items get picked up, trainers beaten and gates opened.
package.path = "bot/modules/?.lua;" .. package.path
memory = nil                                -- (no flag stamp: no route cache - every route is searched)
local W = require("data.world")
W.load(require("data.world_data"))
math.randomseed(tonumber(os.getenv("SEED") or "") or 7)
local names = {"NewBarkTown", "Route29", "CherrygroveCity", "Route30", "Route31", "VioletCity", "Route46", "Route32",
    "ElmsLab", "MrPokemonsHouse", "CherrygrovePokecenter1F", "CherrygroveMart", "VioletPokecenter1F",
    "DarkCaveVioletEntrance", "SproutTower1F", "SproutTower2F", "VioletGym", "Route36", "Route35", "Route43", "GoldenrodCity",
    "MahoganyGym", "IcePath1F", "IcePathB2F", "RocketBaseB2F", "Route40", "Route41", "OlivineCity", "Route42"}
local maps, flags = {}, {}
for _, n in ipairs(names) do
    local k = W.key_of(n)
    if k then
        maps[#maps + 1] = k
        for _, o in ipairs(W.map(k).objs) do
            if o[10] ~= "-1" then flags[#flags + 1] = o[10] end
            if o[11] and o[11] ~= "" then flags[#flags + 1] = o[11] end
        end
    end
end
for _, g in ipairs({W.WARP_IF, W.WARP_FORCE, W.OPEN_IF, W.WALLS_UNTIL, W.WALLS_IF}) do
    for _, tiles in pairs(g) do for _, f in pairs(tiles) do if type(f) == "string" then flags[#flags + 1] = f end end end
end
local set = {}
local function flag(n) return set[n] == true end
local function spot(k)
    local m = W.map(k)
    for _ = 1, 400 do
        local x, y = math.random(0, m.w * 2 - 1), math.random(0, m.h * 2 - 1)
        if W.coll(k, x, y) == 0 then return {map = k, x = x, y = y, face = "Down"} end
    end
end
local function text(p, c)
    if not p then return "none: " .. tostring(c) end
    local t = {}
    for i, m in ipairs(p) do t[i] = m.dir .. m.kind .. m.map .. "," .. m.x .. "," .. m.y .. "," .. m.cost end
    return c .. " " .. table.concat(t, ";")
end
local N, found, tNew, tOld = tonumber(os.getenv("N") or "") or 500, 0, 0, 0
for i = 1, N do
    for _ = 1, math.random(0, 2) do local f = flags[math.random(#flags)]; set[f] = not set[f] end
    local near = math.random() < 0.7 and 12 or #maps
    local a, b = spot(maps[math.random(math.min(near, #maps))]), spot(maps[math.random(math.min(near, #maps))])
    if a and b then
        local o = {flag = flag, trainers = math.random() < 0.3 or nil, cut = math.random() < 0.3, surf = math.random() < 0.2 or nil,
            pacing = math.random() < 0.1 or nil, limit = 9000, slack = 2}
        if math.random() < 0.2 then o.live = {[a.map] = {[(a.x + 1) .. "," .. a.y] = true}} end
        if math.random() < 0.2 then o.block = {[b.map] = {[(b.x + 1) .. "," .. b.y] = true}} end
        W.keep_moves = true
        local t = os.clock(); local p1 = text(W.route(a, b, o)); tNew = tNew + os.clock() - t
        W.keep_moves = false
        t = os.clock(); local p2 = text(W.route(a, b, o)); tOld = tOld + os.clock() - t
        if p1 ~= p2 then error(string.format("route %d differs: %s %d,%d -> %s %d,%d\n%s\n%s", i, W.map(a.map).name, a.x, a.y, W.map(b.map).name, b.x, b.y, p1:sub(1, 300), p2:sub(1, 300))) end
        if not p1:find("^none") then found = found + 1 end
    end
end
-- The flood over everything in reach, with the walks' maps kept.
for i = 1, 6 do
    for _ = 1, 4 do local f = flags[math.random(#flags)]; set[f] = not set[f] end
    local got = {}
    for _, keep in ipairs({true, false}) do
        W.keep_moves = keep
        local all = {}
        for _, k in ipairs(maps) do
            local t = {}
            for tile in pairs(W.reachable(k, flag, {cut = i % 2 == 0}) or {}) do t[#t + 1] = tile end
            table.sort(t)
            all[#all + 1] = k .. ":" .. table.concat(t, " ")
        end
        got[#got + 1] = table.concat(all, "|")
        assert(#got[#got] > 5000, "nothing in reach?")
    end
    assert(got[1] == got[2], "the flood differs")
end
print(string.format("%d routes the same (%d with a way): %.2f s kept, %.2f s anew", N, found, tNew, tOld))
-- The walks of the story's start, one after the other.
set, W.keep_moves = {}, true
W.load(require("data.world_data"))
local function k(n) return W.key_of(n) end
local walks = {{"ElmsLab", 5, 3, "MrPokemonsHouse", 3, 6}, {"Route30", 8, 30, "MrPokemonsHouse", 3, 6}, {"MrPokemonsHouse", 3, 6, "ElmsLab", 4, 5},
    {"Route30", 17, 6, "ElmsLab", 4, 5}, {"CherrygroveCity", 33, 7, "ElmsLab", 4, 5}, {"ElmsLab", 5, 3, "CherrygrovePokecenter1F", 3, 3}}
for _, w in ipairs(walks) do
    local line = string.format("%s -> %s:", w[1], w[4])
    for _, keep in ipairs({false, true, true}) do
        W.keep_moves = keep
        local t = os.clock()
        local p = W.route({map = k(w[1]), x = w[2], y = w[3], face = "Down"}, {map = k(w[4]), x = w[5], y = w[6]}, {flag = flag})
        line = line .. string.format("  %s %.1f ms (%s)", keep and "kept" or "anew", (os.clock() - t) * 1000, p and #p or "no way")
    end
    print(line)
end
print("OK")
