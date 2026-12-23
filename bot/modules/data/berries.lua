-- berries.lua (lives in modules/data/)
-- Fruit trees picked on the way.
--
-- No walk is ever planned to a tree: after a step lands (walker.lua), a
-- tree right beside the player (one tile up, down, left or right) that has
-- fruit today is picked - face it, A, the texts moved on - and the walk
-- plans again from there. Nothing in the log; the count goes to the
-- overlay's "BERRIES COLLECTED" (kept in M.FILE over every session).
--
-- Has fruit: the game's own flags. wFruitTreeFlags (DC27, a bit per tree,
-- set = picked) only counts once today's reset has run: wDailyFlags1 (DC1E)
-- bit 4 clear = a new day, every tree has fruit again (the game resets
-- them the next time any tree is talked to - TryResetFruitTrees).
-- Apricorns (Route 37, 42, Azalea) come from the same trees and count too.
-- The Mart sells them all (mart.lua's RULES.sellAlong, play.lua) - only on
-- a visit it makes anyway.

local M = {}

local DAILY_FLAGS1, ALL_TREES_BIT = 0xDC1E, 4
local TREE_FLAGS = 0xDC27
local ITEMS_COUNT, ITEMS_LIST = 0xD892, 0xD893   -- wNumItems, wItems ({id, qty} pairs)

-- The trees' scripts (maps/*.asm: "Label: fruittree FRUITTREE_x") -> the
-- tree's number (constants/script_constants.asm, 1-based) and its fruit
-- (data/items/fruit_trees.asm).
M.TREES = {
    Route29FruitTree = {1, "BERRY"}, Route30FruitTree1 = {2, "BERRY"}, Route38FruitTree = {3, "BERRY"},
    Route46FruitTree1 = {4, "BERRY"}, Route30FruitTree2 = {5, "PSNCUREBERRY"}, Route33FruitTree = {6, "PSNCUREBERRY"},
    Route31FruitTree = {7, "BITTER_BERRY"}, Route43FruitTree = {8, "BITTER_BERRY"}, VioletCityFruitTree = {9, "PRZCUREBERRY"},
    Route46FruitTree2 = {10, "PRZCUREBERRY"}, Route35FruitTree = {11, "MYSTERYBERRY"}, Route45FruitTree = {12, "MYSTERYBERRY"},
    Route36FruitTree = {13, "ICE_BERRY"}, Route26FruitTree = {14, "ICE_BERRY"}, Route39FruitTree = {15, "MINT_BERRY"},
    Route44FruitTree = {16, "BURNT_BERRY"}, Route37FruitTree1 = {17, "RED_APRICORN"}, Route37FruitTree2 = {18, "BLU_APRICORN"},
    Route37FruitTree3 = {19, "BLK_APRICORN"}, WhiteApricornTree = {20, "WHT_APRICORN"}, Route42FruitTree1 = {21, "PNK_APRICORN"},
    Route42FruitTree2 = {22, "GRN_APRICORN"}, Route42FruitTree3 = {23, "YLW_APRICORN"}, Route11FruitTree = {24, "BERRY"},
    Route2FruitTree = {25, "PSNCUREBERRY"}, Route1FruitTree = {26, "BITTER_BERRY"}, Route8FruitTree = {27, "PRZCUREBERRY"},
    PewterCityFruitTree1 = {28, "ICE_BERRY"}, PewterCityFruitTree2 = {29, "MINT_BERRY"}, FuchsiaCityFruitTree = {30, "BURNT_BERRY"},
}
-- Everything a tree gives: the Mart's sellAlong list.
function M.fruits()
    local out = {}
    for _, t in pairs(M.TREES) do out[t[2]] = true end
    return out
end

M.enabled = true
M.total = 0            -- picked over every session (the overlay's count)
M.FILE = nil           -- where M.total is kept (play sets it; nil: memory only - tests)
M.on_change = nil      -- function(total): the overlay's feed (the launcher sets it)
-- A tree that gave nothing although its flag said fruit (the bag full, an
-- A lost): not tried again for this long.
M.RETRY_SECONDS = 1800
M.skip = {}            -- {[tree number] = os.time() until}

local World, State, ItemIds

function M.setup(world, state, itemIds)
    World, State, ItemIds = world, state, itemIds
    M.byMap = nil
end

function M.load()
    if not M.FILE then return end
    local f = io.open(M.FILE, "r")
    if f then M.total = math.max(0, math.floor(tonumber(f:read("l") or "") or 0)); f:close() end
end

local function save()
    if not M.FILE then return end
    local f = io.open(M.FILE, "w")
    if f then f:write(tostring(M.total), "\n"); f:close() end
end

function M.add(n)
    M.total = M.total + n
    save()
    if M.on_change then pcall(M.on_change, M.total) end
end

-- {[map key] = {{x, y, n, fruit}, ...}} from the map data (built once).
function M.trees_by_map()
    if M.byMap then return M.byMap end
    local by = {}
    for key, m in pairs(World.data.maps) do
        for _, o in ipairs(m.objs or {}) do
            local t = o[3] == "FRUIT_TREE" and M.TREES[o[9]]
            if t then
                by[key] = by[key] or {}
                table.insert(by[key], {x = o[1], y = o[2], n = t[1], fruit = t[2]})
            end
        end
    end
    M.byMap = by
    return by
end

-- Does tree n have fruit right now (the game's flags)?
function M.has_fruit(n)
    if (State.read8(DAILY_FLAGS1) >> ALL_TREES_BIT) & 1 == 0 then return true end
    local i = n - 1
    return (State.read8(TREE_FLAGS + (i >> 3)) >> (i & 7)) & 1 == 0
end

-- How many of item id the ITEMS pocket holds, and how many kinds it has.
function M.bag_count(id)
    local n = State.read8(ITEMS_COUNT)
    if n > 20 then return 0, 20 end
    local q = 0
    for i = 0, n - 1 do
        if State.read8(ITEMS_LIST + i * 2) == id then q = q + State.read8(ITEMS_LIST + i * 2 + 1) end
    end
    return q, n
end

-- Room for one more of it: a stack under 99 it already has, or a free slot
-- with M.KEEP_FREE kinds left over for the Mart's supplies.
M.KEEP_FREE = 3
function M.has_room(id)
    local q, kinds = M.bag_count(id)
    if q > 0 and q % 99 ~= 0 then return true end
    return kinds < 20 - M.KEEP_FREE
end

local DIRS = {{0, -1, "Up"}, {0, 1, "Down"}, {-1, 0, "Left"}, {1, 0, "Right"}}

M.DETOUR = 4          -- most steps a walk goes out of its way for one

-- Tree t has fruit now, isn't being left alone, and the bag has room.
function M.pickable(t, now)
    if not M.enabled then return false end
    if (M.skip[t.n] or 0) > (now or os.time()) or not M.has_fruit(t.n) then return false end
    local id = ItemIds and ItemIds[t.fruit]
    return not id or M.has_room(id)
end
-- The four tiles beside tree t.
function M.stands(t)
    local out = {}
    for _, d in ipairs(DIRS) do out[#out + 1] = {t.x - d[1], t.y - d[2]} end
    return out
end

-- A tree right beside (map, x, y) with fruit now and room for it: the tree
-- and the way to face it - else nil.
function M.beside(map, x, y, now)
    if not M.enabled then return nil end
    local list = M.trees_by_map()[map]
    if not list then return nil end
    now = now or os.time()
    for _, t in ipairs(list) do
        for _, d in ipairs(DIRS) do
            if x + d[1] == t.x and y + d[2] == t.y then
                if (M.skip[t.n] or 0) <= now and M.has_fruit(t.n) then
                    local id = ItemIds and ItemIds[t.fruit]
                    if not id or M.has_room(id) then return t, d[3], id end
                end
            end
        end
    end
    return nil
end

return M
