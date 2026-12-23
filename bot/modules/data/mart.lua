-- mart.lua (lives in modules/data/)
-- Shops at a Poke Mart the way a player does it: talk to the clerk, BUY,
-- the item, how many, YES - then QUIT. Called by the walker after healing
-- at a Pokemon Center in a town with a Mart (data/walker.lua). Goldenrod
-- has none: its Dept Store's 2F, two clerks, a buy() at each (M.SHOPS).
--
-- What it buys: POTIONs up to 5 in the bag
-- (any potion counts), ANTIDOTEs up to 3, then POKe BALLs with whatever is
-- left - never going under ₽500. Balls alone (stock full) only when it can
-- get at least 10. Prices are the game's (ItemAttributes in
-- battle_data.lua); what the Mart sells is read from it (wCurMartItems)
-- once the list is open, so a Mart without balls just doesn't sell any.
--
-- Selling (M.RULES.sell, 2026-11-14): before buying it chooses SELL and
-- sells all of each item on the list that's in the bag's ITEMS pocket - the
-- Big Mushrooms the wild Paras hold (data/item_farm.lua takes them). Selling first, so the money buys the balls.
-- The game pays half the list price; that's checked (hMoneyTemp) before YES.
--
-- Each menu is recognised by the game's own routine for it (ROM hooks); the
-- total the game asks for (hMoneyTemp) is checked against ours before YES,
-- and the bag and money are compared before and after for the log.
--
-- M.plan and M.sell_plan are plain functions on tables, tested offline.

local M = {}

local Screen = require("data.screen")
local D, State, ButtonWait
local log = print
-- on_sold(each, total): after a sale - each {id, name, qty, money}, total
-- the money it brought (set by play: the overlay's money line). nil: none.
M.on_sold = nil
-- before_sell(say): run at the counter before a visit that sells the
-- berries along (set by play: held items given first - a Berry picked up
-- on the way to the Center goes to an empty-handed fighter, the Mart sells
-- what's left; the replay test, 2026-12-01: the Dept Store sold it). nil:
-- none.
M.before_sell = nil

M.RULES = {
    stock = {{"POTION", 5, potions = true}, {"ANTIDOTE", 3}},   -- buy up to this many
    ball = "POKE_BALL",                                        -- then these with the rest
    minBalls = 10,                                             -- ...only balls to buy: at least this many, or none
    floor = 500,                                               -- never under this much money
    -- Under minBalls balls: the balls may go under the floor, and any
    -- number is worth it. Potions and Antidotes keep the floor.
    lowBuysAll = true,
    -- What to sell, all of it, at every Mart visit: {BIG_MUSHROOM = true}
    -- (names or item ids; a list of names works too). ITEMS-pocket items
    -- only. Empty: no selling (play.lua fills it in).
    sell = {},
    -- Sold too whenever the bot is at a Mart anyway - never a reason to go,
    -- and not in the log: the fruit trees' berries and Apricorns.
    sellAlong = {},
}
-- What counts as a potion in the bag (not berries - they're held items).
local POTIONS = {POTION = true, SUPER_POTION = true, HYPER_POTION = true, MAX_POTION = true, FULL_RESTORE = true,
    FRESH_WATER = true, SODA_POP = true, LEMONADE = true, MOOMOO_MILK = true}

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (pokecrystal11.sym; English Crystal 1.0 and 1.1 share them)
local HOOKS = {
    topMenu = rom(0x05, 0x5B6E),      -- StandardMart.TopMenu: BUY / SELL / QUIT
    list = rom(0x05, 0x5CEF),         -- BuyMenuLoop: the list of what's for sale
    qty = rom(0x09, 0x4FF9),          -- Toss_Sell_Loop: "How many?"
    qtyLoop = rom(0x09, 0x4FFE),      -- Toss_Sell_Loop.loop: once per redraw while it's up
    confirm = rom(0x05, 0x5D97),      -- MartConfirmPurchase: "That will be ₽N. OK?"
    quit = rom(0x05, 0x5BA3),         -- StandardMart.Quit: "Please come again!"
    -- Selling (engine/items/mart.asm SellMenu, engine/items/pack.asm):
    sellPack = rom(0x04, 0x46BE),     -- DepositSellPack: the bag, to pick what to sell (each pick, each pocket)
    sellQtyDone = rom(0x05, 0x5F23),  -- SellMenu.okay_to_sell + 18: SelectQuantityToSell has returned (A or B)
}
local A = {
    menuY = 0xCFA9, scroll = 0xD0E4,
    martCount = 0xD0F0, martItems = 0xD0F1,   -- wCurMartCount, wCurMartItems (ids, then 0xFF)
    qty = 0xD10C,                              -- wItemQuantityChange
    haveQty = 0xD10D,                          -- wItemQuantity: how many the bag has (selling: the most)
    pocket = 0xCF65,                           -- wCurPocket: 0 = ITEMS
    total = 0xFFC3,                            -- hMoneyTemp: the price asked, 3 bytes
}

local H = {}

function M.setup(battleData, state, buttonWait, mem, logger)
    D, State, ButtonWait = battleData, state, buttonWait
    M._mem = mem          -- (its hook group switched on around the entry points below)
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "Mart " .. name, nil, "Mart")
        end
    end
end

local IDS = nil
local function id_of(name)
    if not IDS then
        if not D then return nil end
        IDS = {}; for id, n in pairs(D.items) do IDS[n] = id end
    end
    return IDS[name]
end

function M.item_name(id, n)
    local s = (D.items[id] or ("item #" .. id)):gsub("_", " "):lower():gsub("(%a)(%w*)", function(a, b) return a:upper() .. b end)
    if n and n ~= 1 then s = s .. "s" end
    return s
end

-- How many of each the bag has: {[id] = count}, with potions = all potions.
function M.counts(items, balls)
    local have = {potions = 0}
    for id, q in pairs(items) do
        have[id] = (have[id] or 0) + q
        if POTIONS[D.items[id]] then have.potions = have.potions + q end
    end
    have.balls = 0
    for id, q in pairs(balls or {}) do have[id] = (have[id] or 0) + q; have.balls = have.balls + q end
    return have
end

-- Few enough balls that any number is worth a trip, and the floor goes too?
function M.short_of_balls(balls, rules)
    rules = rules or M.RULES
    return rules.lowBuysAll and balls < (rules.minBalls or 1) or false
end

-- What to buy: have (M.counts), money, sells {[id] = price} -> {{id, qty,
-- price}, ...} in the order bought. Stock first, then balls with the rest.
-- o.stockBought: this visit bought stock already from another clerk (the
-- Goldenrod Dept Store's potions clerk, then its ball clerk - M.SHOPS): the
-- balls count as "buying stock anyway", any number of them, as at a Mart
-- that sells both.
function M.plan(have, money, sells, rules, o)
    rules = rules or M.RULES
    local budget = money - rules.floor
    local out = {}
    local ballId = id_of(rules.ball)
    -- (a Mart without the everyday ball - Saffron, Cerulean: its cheapest
    -- ball instead; the stock-take run, 2026-12-07: at 54 balls it walked to
    -- the Saffron Mart for Poke Balls again and again and bought nothing)
    if next(sells) ~= nil and not sells[ballId] then
        for _, n in ipairs(rules.ballsInstead or {"GREAT_BALL", "ULTRA_BALL"}) do
            local id = id_of(n)
            -- (not one already at 99 - the Gold run, 2026-12-13: Cerulean's
            -- Great Balls were full, nothing was bought, every Center visit)
            if id and sells[id] and sells[id] > 0 and (have[id] or 0) < 99 then ballId = id; break end
        end
    end
    local ballP = sells[ballId] or (D.prices[ballId] and D.prices[ballId][1]) or 0
    -- (only where this shop sells the ball - Cherrygrove before the Pokedex
    -- doesn't: its Potions as ever; review, 2026-11-16)
    local reserveHold = (rules.reserve and sells[ballId]) and math.max(0, rules.reserve - (have.balls or 0)) * ballP or 0
    for _, r in ipairs(rules.stock) do
        local id = id_of(r[1])
        local got = r.potions and have.potions or (have[id] or 0)
        local price = sells[id]
        -- (an optional entry - Great Balls - never at the cost of the
        -- everyday balls: the money for rules.keepBalls of rules.ball stays)
        local avail = budget - reserveHold
        if r.optional then
            avail = budget - math.max(reserveHold, math.max(0, (rules.keepBalls or 30) - (have[ballId] or 0)) * ballP)
        end
        if price and price > 0 and got < r[2] and avail >= price then
            local q = math.min(r[2] - got, avail // price)
            out[#out + 1] = {id, q, price}
            budget = budget - q * price
        end
    end
    -- Balls with the rest - any number when we're buying stock anyway, else
    -- only when it's at least rules.minBalls (no trips for 2 balls).
    local ball = ballId
    local price = sells[ball]
    local empty = M.short_of_balls(have.balls or 0, rules)
    if empty then budget = budget + (rules.floor or 0) end   -- (under minBalls: the floor too)
    if price and price > 0 and budget >= price then
        local q = math.min(99 - (have[ball] or 0), budget // price)
        local anyway = #out > 0 or (o and o.stockBought)
        -- (under the reserve: any number - the gap to it is what counts)
        local below = rules.reserve and (have.balls or 0) < rules.reserve
        if q > 0 and (anyway or empty or below or q >= (rules.minBalls or 1)) then out[#out + 1] = {ball, q, price} end
    end
    return out
end

-- ------------------------------------------------------------ where to shop

-- A town's shop when it isn't "<town>Mart" with one clerk. Goldenrod has no
-- Mart: its Dept Store's 2F has two clerks (maps/GoldenrodDeptStore2F.asm,
-- data/items/marts.asm MART_GOLDENROD_2F_1 / _2) - each sells only its own
-- list, so a visit is a talk to each clerk that sells something wanted.
-- {x, y} of the clerk's object; sells: its list (names), nil = whatever its
-- wCurMartItems says (a one-clerk Mart).
M.SHOPS = {
    Goldenrod = {mart = "GoldenrodDeptStore2F", name = "Goldenrod Dept Store", clerks = {
        {13, 5, sells = {"POTION", "SUPER_POTION", "ANTIDOTE", "PARLYZ_HEAL", "AWAKENING", "BURN_HEAL", "ICE_HEAL"}},
        {13, 6, sells = {"POKE_BALL", "GREAT_BALL", "ESCAPE_ROPE", "REPEL", "REVIVE", "FULL_HEAL", "POKE_DOLL", "FLOWER_MAIL"}}}},
    -- (the Indigo Plateau has no Mart: its clerk stands in the Center,
    -- IndigoPlateauPokecenter1F 11,7 - MART_INDIGO_PLATEAU)
    IndigoPlateau = {mart = "IndigoPlateauPokecenter1F", name = "Indigo Plateau shop", clerks = {{11, 7}}},
}

-- The shop a town's Center sends us to: {key (world map key), name,
-- clerks = {{x, y, sells = {[id] = true} or nil}, ...}}, or nil (no Mart in
-- that town). world: data/world.lua. The default: "<town>Mart" and its
-- first CLERK.
function M.shop_of(town, world)
    local s = M.SHOPS[town]
    if s then
        local key = world.key_of(s.mart)
        if not key then return nil end
        local clerks = {}
        for _, c in ipairs(s.clerks) do
            local set = nil
            if c.sells then
                set = {}
                for _, n in ipairs(c.sells) do local id = id_of(n); if id then set[id] = true end end
            end
            clerks[#clerks + 1] = {c[1], c[2], sells = set}
        end
        return {key = key, name = s.name or (town .. " Mart"), clerks = clerks}
    end
    local key = world.key_of(town .. "Mart")
    if not key then return nil end
    for _, o in ipairs(world.map(key).objs or {}) do
        if o[3] == "CLERK" then return {key = key, name = town .. " Mart", clerks = {{o[1], o[2]}}} end
    end
    return nil
end

-- The clerks to talk to for a plan (M.wants' list), in the shop's order:
-- each one that sells something on it (a clerk without a list: always). Only
-- selling on it: the first clerk (any clerk buys).
function M.clerks_for(shop, want)
    local out = {}
    for _, c in ipairs(shop.clerks) do
        local needed = c.sells == nil
        for _, e in ipairs(want or {}) do
            if not e.sell and c.sells and c.sells[e[1]] then needed = true end
        end
        if needed then out[#out + 1] = c end
    end
    if #out == 0 and shop.clerks[1] then out[1] = shop.clerks[1] end
    return out
end

function M.describe(list)
    local t = {}
    for _, e in ipairs(list) do
        if e.sell then
            t[#t + 1] = string.format("selling %d %s ($%d)", e[2], M.item_name(e[1], e[2]), (e[2] * e[3]) // 2)
        else
            t[#t + 1] = string.format("%d %s", e[2], M.item_name(e[1], e[2]))
        end
    end
    return table.concat(t, ", ")
end

-- ------------------------------------------------------------ selling

-- Can the Mart buy it from the ITEMS pocket, for something? (Key items,
-- balls and TMs aren't in that pocket; a $0 or $1 item pays nothing.)
function M.sellable(id)
    local p = D.prices[id]
    return p ~= nil and p[2] == "ITEM" and (p[1] or 0) >= 2
end

-- The sell list as a set of ids: rules.sell may be {NAME = true}, {[id] =
-- true} or {"NAME", ...}.
function M.sell_ids(rules)
    rules = rules or M.RULES
    local set = {}
    for k, v in pairs(rules.sell or {}) do
        local id = nil
        if type(v) == "string" then id = id_of(v)
        elseif v then id = type(k) == "number" and k or id_of(k) end
        if id then set[id] = true end
    end
    return set
end

-- What to sell: items {[id] = count} (the ITEMS pocket) -> {{id, qty,
-- price, sell = true}, ...} by id, all of each. price = the list price
-- (the game pays half: (qty * price) // 2, as Sell_HalvePrice does).
function M.sell_plan(items, rules)
    local set = M.sell_ids(rules)
    local out = {}
    for id, q in pairs(items or {}) do
        if set[id] and q > 0 and M.sellable(id) then out[#out + 1] = {id, q, D.prices[id][1], sell = true} end
    end
    table.sort(out, function(a, b) return a[1] < b[1] end)
    return out
end

-- What a sell plan pays.
function M.sale_value(list)
    local s = 0
    for _, e in ipairs(list or {}) do if e.sell then s = s + (e[2] * e[3]) // 2 end end
    return s
end

-- ------------------------------------------------------------ tidying the bag

-- The ITEMS pocket holds M.ITEMS_MAX kinds. Once fewer than
-- RULES.tidyAt slots are free, the lowest-ranked kinds are sold until
-- RULES.tidyFree are. Ranks (M.tier):
--   0 kept: what the bot uses - the potions, Revives, the cures, what the
--     Mart buys, the evolution stones, the berries (sold along anyway), the
--     best hold items, and anything rules.keep(id) says to keep.
--   1 sold first: what the bot never uses (Rare Candy, vitamins, PP Up,
--     Ethers, Elixers, trade items) - the cheapest stack first.
--   2 sold next: other hold items (the type boosts) - the cheapest first.
M.ITEMS_MAX = 20
M.RULES.tidyAt, M.RULES.tidyFree = 4, 7
local KEEP = {HP_UP = true, PROTEIN = true, IRON = true, CARBOS = true, CALCIUM = true, PP_UP = true, RARE_CANDY = true,
    REVIVE = true, MAX_REVIVE = true, FULL_HEAL = true, ANTIDOTE = true, PARLYZ_HEAL = true,
    AWAKENING = true, BURN_HEAL = true, ICE_HEAL = true,
    FIRE_STONE = true, WATER_STONE = true, THUNDERSTONE = true, LEAF_STONE = true, MOON_STONE = true,
    SUN_STONE = true,
    LEFTOVERS = true, LUCKY_EGG = true, AMULET_COIN = true, FOCUS_BAND = true, KINGS_ROCK = true,
    SCOPE_LENS = true, QUICK_CLAW = true, BRIGHTPOWDER = true, EXP_SHARE = true}

function M.tier(id, rules)
    rules = rules or M.RULES
    if not M.sellable(id) then return 0 end
    local n = D.items[id] or ""
    if KEEP[n] or POTIONS[n] or n:find("BERRY") or n:find("APRICORN") then return 0 end
    for _, r0 in ipairs(rules.stock or {}) do if id_of(r0[1]) == id then return 0 end end
    if rules.keep and rules.keep(id) then return 0 end
    return (D.held and D.held[id]) and 2 or 1
end

-- A kind the bot never uses or a spare hold item (rank 1 or 2), by name
-- (data/items.lua: picked up only while the bag has room to spare).
-- (Not what every visit sells for money anyway - a Nugget is $5000.)
function M.junk(name)
    local id = id_of(name)
    return id ~= nil and not M.sell_ids()[id] and M.tier(id) > 0
end

-- Kept kinds (rank 0) that may still go to make room for a better one
-- lying on the ground (M.tidy_plan's rules.waiting): never what the Mart
-- buys for the bot (rules.stock), never the vitamins, PP UP and Rare Candy, the evolution stones or the held
-- items kept for the team (PROTECT), nor rules.keep's - and only what the
-- Mart buys at all. The cures, the berries, the potions it doesn't stock.
local PROTECT = {HP_UP = true, PROTEIN = true, IRON = true, CARBOS = true, CALCIUM = true, PP_UP = true, RARE_CANDY = true,
    FIRE_STONE = true, WATER_STONE = true, THUNDERSTONE = true, LEAF_STONE = true, MOON_STONE = true, SUN_STONE = true,
    LEFTOVERS = true, LUCKY_EGG = true, AMULET_COIN = true, FOCUS_BAND = true, KINGS_ROCK = true,
    SCOPE_LENS = true, QUICK_CLAW = true, BRIGHTPOWDER = true, EXP_SHARE = true}
function M.displaceable(id, rules)
    rules = rules or M.RULES
    if not M.sellable(id) or M.tier(id, rules) ~= 0 or PROTECT[D.items[id] or ""] then return false end
    for _, r0 in ipairs(rules.stock or {}) do if id_of(r0[1]) == id then return false end end
    return not (rules.keep and rules.keep(id))
end

-- slots: the ITEMS pocket {{id, qty}, ...}; sold: {[id] = true} already
-- being sold. -> {{id, qty, price, sell = true, tidy = true}, ...}: what to
-- sell besides, lowest rank first (nothing while RULES.tidyAt are free).
M.KEEP_FREE = 3      -- (data/items.lua's ITEMS_KEEP_FREE: a new kind is taken below 20 - 3)
function M.tidy_plan(slots, sold, rules)
    rules = rules or M.RULES
    local kinds, byId, cands, kept = 0, {}, {}, {}
    for _, s in ipairs(slots or {}) do
        if s[2] > 0 and not (sold and sold[s[1]]) then
            kinds = kinds + 1
            local c = byId[s[1]]
            if c then c[2], c.slots = c[2] + s[2], c.slots + 1
            else
                local t = M.tier(s[1], rules)
                c = {s[1], s[2], (D.prices[s[1]] or {})[1] or 0, sell = true, tidy = true, tier = t, slots = 1}
                byId[s[1]] = c
                if t > 0 then cands[#cands + 1] = c
                elseif M.displaceable(s[1], rules) then kept[#kept + 1] = c end
            end
        end
    end
    local free = M.ITEMS_MAX - kinds
    local out = {}
    if free < (rules.tidyAt or 4) then
        table.sort(cands, function(a, b)
            if a.tier ~= b.tier then return a.tier < b.tier end
            local va, vb = a[2] * a[3], b[2] * b[3]
            if va ~= vb then return va < vb end
            return a[1] < b[1]
        end)
        for _, c in ipairs(cands) do
            if free >= (rules.tidyFree or 7) then break end
            out[#out + 1] = c; free = free + c.slots
        end
    end
    local okW, waiting = true, rules.waiting
    if type(waiting) == "function" then okW, waiting = pcall(waiting) end
    if not okW or type(waiting) ~= "table" or #waiting == 0 then return out end
    local best, names = 0, {}
    for _, w in ipairs(waiting) do
        best = math.max(best, (w[2] or 1) * ((D.prices[w[1]] or {})[1] or 0))
        names[#names + 1] = M.item_name(w[1])
    end
    local need = M.KEEP_FREE + #waiting
    if free >= need then return out end
    table.sort(kept, function(a, b)
        local va, vb = a[2] * a[3], b[2] * b[3]
        if va ~= vb then return va < vb end
        return a[1] < b[1]
    end)
    for _, c in ipairs(kept) do
        if free >= need or c[2] * c[3] >= best then break end
        c.room = true
        out[#out + 1] = c; free = free + c.slots
    end
    if #out > 0 then out.waitingNames = names end
    return out
end

-- ------------------------------------------------------------ reading RAM

local function r(a) return State.read8(a) end

-- The ITEMS pocket in its order: {{id, qty}, ...} (wNumItems, wItems).
local function bag_slots()
    local out = {}
    local n = r(0xD892)
    if n > 20 then n = 0 end
    for i = 0, n - 1 do out[#out + 1] = {r(0xD893 + i * 2), r(0xD894 + i * 2)} end
    return out
end

local function items_now()
    local items = {}
    for _, s in ipairs(bag_slots()) do items[s[1]] = (items[s[1]] or 0) + s[2] end
    return items
end

local function bag_now()
    return M.counts(items_now(), State.balls())
end

-- What the ball the rules buy costs (list price).
function M.ball_price()
    local id = id_of(M.RULES.ball)
    return D.prices[id] and D.prices[id][1] or 200
end

-- Worth a visit? The plan at the game's list prices, as if the Mart sells
-- everything we buy. nil, or the plan - the selling first ({..., sell =
-- true} entries, M.describe says "selling ..."), and the buying with the
-- money the selling brings.
function M.wants()
    local sells = {}
    -- (an optional entry - Great Balls - is bought where it's on sale, but
    -- is never itself a reason to go to a Mart: the Azalea Mart has none)
    for _, r0 in ipairs(M.RULES.stock) do
        if not r0.optional then local id = id_of(r0[1]); sells[id] = D.prices[id][1] end
    end
    local ball = id_of(M.RULES.ball)
    -- (not before any Mart sells them - the "Shopping at the Cherrygrove
    -- Mart: ... 7 Poke Balls" that bought none, 2026-12-18; M.balls_on_sale
    -- is set by play)
    if not M.balls_on_sale or M.balls_on_sale() then sells[ball] = D.prices[ball][1] end
    local out = M.sell_plan(items_now())
    local sold = M.sell_ids({sell = M.RULES.sellAlong})
    for _, e in ipairs(out) do sold[e[1]] = true end
    for _, e in ipairs(M.tidy_plan(bag_slots(), sold)) do out[#out + 1] = e end
    local p = M.plan(bag_now(), State.money() + M.sale_value(out), sells)
    for _, e in ipairs(p) do out[#out + 1] = e end
    return #out > 0 and out or nil
end

-- The everyday ball's item id (play's Walker.supply: does a trip buy any?).
function M.ball_id() return id_of(M.RULES.ball) end

-- What this Mart sells: {[id] = price}, and the list order {id, ...}.
local function for_sale()
    local sells, order = {}, {}
    for i = 0, math.min(r(A.martCount), 20) - 1 do
        local id = r(A.martItems + i)
        if id == 0xFF then break end
        order[#order + 1] = id
        sells[id] = D.prices[id] and D.prices[id][1] or 0
    end
    return sells, order
end

-- ------------------------------------------------------------ driving it

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function take(name) local f = H[name]; H[name] = nil; return f ~= nil end

local function cursor_to(y)
    for _ = 1, 12 do
        local cy = r(A.menuY)
        if cy == y then return true end
        press(cy < y and "Down" or "Up")
        frames(4)
    end
    return r(A.menuY) == y
end

local function list_to(i)
    for _ = 1, 40 do
        local at = r(A.scroll) + r(A.menuY) - 1
        if at == i then return true end
        press(at < i and "Down" or "Up")
        frames(4)
    end
    return false
end

-- The "How many?" box reads the pad once per redraw (it reprints the price
-- each time, several frames), so a short tap can fall between two reads and
-- never count. Each press: wait until the number really changed.
-- most (selling: all the bag has): Down from 1 goes round to it in one
-- press (BuySellToss_InterpretJoypad .down).
local function qty_to(q, most)
    for _ = 1, 60 do
        local now = r(A.qty)
        if now == q then return true end
        local d = q - now
        press((most and q == most and now == 1) and "Down"
            or d >= 10 and "Right" or d <= -10 and "Left" or d > 0 and "Up" or "Down")
        for _ = 1, 20 do
            if r(A.qty) ~= now then break end
            emu.frameadvance()
        end
    end
    return r(A.qty) == q
end

-- The "How many?" box has gone (its loop hasn't run for 20 frames).
local function qty_gone()
    return H.qtyLoop == nil or emu.framecount() - H.qtyLoop > 20 or emu.framecount() < H.qtyLoop
end

-- Hold btn until done() (or n frames): for screens that read the pad
-- less than every frame. Then let go.
local function hold_until(btn, done, n)
    for _ = 1, n or 40 do
        if done() then break end
        joypad.set({[btn] = true}); emu.frameadvance()
    end
    emu.frameadvance()
    return done()
end

-- Let frames pass until a menu is waiting for a button (up to n).
local function wait_menu(n)
    for _ = 1, n or 180 do
        if Screen.menu_waiting() then return true end
        emu.frameadvance()
    end
    return false
end

-- Standing at the counter facing the clerk: talk, buy what the plan says,
-- QUIT. opts.say for the log. Returns the list bought ({{id, qty}, ...}).
-- opts.plan(have, money, sells) -> the list to buy instead of M.plan's
-- (data/items.lua: TMs at a department store).
-- Selling first: anything on the sell list (M.RULES.sell, or opts.sell -
-- the same forms; opts.sell = false: none) in the ITEMS pocket - SELL, each
-- item, all of it, YES - then BUY. Returns bought, sold ({{id, qty}, ...}).
-- Every menu is answered once it's waiting (Screen.menu_waiting), and a
-- watchdog answers a YES/NO nobody did within 2 seconds, and backs out of
-- any other menu left waiting 6 seconds - logging the screen either way.
function M.buy(opts)
    opts = opts or {}
    local say = opts.say or log
    -- (held items first - before the bag is looked at: what's given isn't sold)
    if opts.sell == nil and M.before_sell then
        local okB, errB = pcall(M.before_sell, say)
        if not okB then say("(Held items before the Mart went wrong: " .. tostring(errB) .. ")") end
    end
    for k in pairs(H) do H[k] = nil end
    local before, money0 = bag_now(), State.money()
    local itemsBefore = items_now()
    local todo, current, planned, quitting = nil, nil, false, false
    -- selling: the set of ids, tries per id (twice at most - a "can't buy
    -- that" doesn't loop), the item being sold {id, qty, price}
    local sellSet = opts.sell == false and {} or M.sell_ids(opts.sell ~= nil and {sell = opts.sell} or M.RULES)
    local loudSet = M.sell_ids(opts.sell ~= nil and {sell = opts.sell} or M.RULES)
    local quiet = opts.sell == nil and M.sell_ids({sell = M.RULES.sellAlong}) or {}
    for id in pairs(quiet) do sellSet[id] = true end
    -- (the bag nearly full: the lowest-ranked kinds too - M.tidy_plan)
    if opts.sell == nil then
        local tidy = M.tidy_plan(bag_slots(), sellSet)
        if #tidy > 0 then
            local t = {}
            for _, e in ipairs(tidy) do sellSet[e[1]] = true; loudSet[e[1]] = true; t[#t + 1] = M.item_name(e[1], e[2]) end
            say("The bag is nearly full - selling the least useful: " .. table.concat(t, ", ")
                .. (tidy.waitingNames and (" (room for " .. table.concat(tidy.waitingNames, ", ") .. ", left on the ground)") or "") .. ".")
        end
    end
    local tried, sellCur, sellChosen, selling, moneySold, pocketTries = {}, nil, false, false, nil, 0
    local function next_sell()
        for i, s in ipairs(bag_slots()) do
            if sellSet[s[1]] and s[2] > 0 and M.sellable(s[1]) and (tried[s[1]] or 0) < 2 then return i - 1, s end
        end
        return nil
    end
    -- (talking to the clerk: A until the clerk's script runs or a Mart
    -- screen's hook fires - up to 3 presses, as walker.talk_to_nurse. An A
    -- sent while go_talk's last step or turn is finishing is lost, and the
    -- visit was over in 5 seconds with nothing bought and nothing said:
    -- audit, 2026-11-15)
    local function answered()
        if (State.real_script or State.script_running)() then return true end
        for _, k in ipairs({"topMenu", "list", "sellPack", "qty", "confirm", "quit"}) do if H[k] then return true end end
        return false
    end
    local talked = false
    for _ = 1, 3 do
        press("A")
        for _ = 1, 40 do
            if answered() then talked = true; break end
            emu.frameadvance()
        end
        if talked then break end
    end
    if not talked then say("(The clerk didn't answer A three times - " .. Screen.text() .. ")") end
    local n, ended = 0, 0
    local yesNoFor, menuFor = Screen.watch(), Screen.watch()
    local function sell_confirm()
        -- "I can pay you $X. Is that OK?" then YES/NO: half the list price
        -- for each (Sell_HalvePrice), or NO. The price text waits for a
        -- button before "Is that OK?" (a "para" - data/text/common_3.asm):
        -- A on that, else the box never comes (nothing was ever sold - the
        -- berry test, 2026-11-22; replays show the same with Big Mushrooms)
        for _ = 1, 400 do
            if Screen.yes_no_waiting() then break end
            if ButtonWait.waiting() then ButtonWait.advance(press, "A") else emu.frameadvance() end
        end
        local asked = r(A.total) * 65536 + r(A.total + 1) * 256 + r(A.total + 2)
        local want = sellCur and (sellCur[2] * sellCur[3]) // 2 or 0
        if sellCur and asked == want then
            Screen.answer(true, press)
        else
            say(string.format("(The Mart offers $%d, I worked out $%d - saying no.)", asked, want))
            Screen.answer(false, press)
        end
        sellCur = nil
    end
    local function confirm()
        -- "N ITEM(S) will be $X." then YES/NO: answer once the box is up
        -- (the text prints first - a press during it only hurries the text)
        Screen.wait_yes_no(300)
        local asked = r(A.total) * 65536 + r(A.total + 1) * 256 + r(A.total + 2)
        if current and asked == current[2] * current[3] then
            Screen.answer(true, press)
        else
            say(string.format("(The Mart asks $%d, I worked out $%d - saying no.)", asked, current and current[2] * current[3] or 0))
            Screen.answer(false, press)
        end
        current = nil
    end
    -- (the last frame a Mart screen's hook fired, and whether any did: a
    -- Mart menu seen means the visit isn't over until QUIT)
    local lastHook, seenMenu = emu.framecount(), false
    local function hooked()
        for _, k in ipairs({"topMenu", "list", "sellPack", "qty", "confirm", "quit"}) do
            if H[k] then lastHook = emu.framecount(); if k ~= "quit" then seenMenu = true end end
        end
    end
    while n < 60 * 120 do
        hooked()
        if take("quit") then
            quitting = true
        elseif take("topMenu") then
            wait_menu()
            if selling then selling = false; sellCur = nil; moneySold = State.money() end   -- (back from SELL)
            if not sellChosen and n <= 60 * 90 and next_sell() then
                sellChosen, selling, pocketTries = true, true, 0
                cursor_to(2); press("A")          -- SELL
            elseif planned and #todo == 0 then
                quitting = true
                cursor_to(3); press("A")          -- QUIT
            elseif n > 60 * 90 then
                cursor_to(3); press("A")
            else
                cursor_to(1); press("A")          -- BUY
            end
            n = n + 30
        elseif take("list") then
            wait_menu()
            local sells, order = for_sale()
            if not planned then
                todo = (opts.plan or M.plan)(bag_now(), State.money(), sells)
                planned = true
                if #todo == 0 then say("(Nothing here I need, or the money's at the floor.)") end
            end
            current = table.remove(todo, 1)
            local at = nil
            if current then for k, id in ipairs(order) do if id == current[1] and not at then at = k - 1 end end end
            if current and at and list_to(at) then
                frames(6)
                local ok = false
                for _ = 1, 3 do
                    if hold_until("A", function() return H.qty ~= nil or H.confirm ~= nil end, 30) then ok = true; break end
                    frames(10)
                end
                if not ok then
                    say("(The Mart's list didn't take A - backing out of it.)")
                    current = nil; todo = {}
                    press("B")
                end
            else
                current = nil; todo = {}
                press("B")                        -- out of the list ("Anything else?")
            end
            n = n + 40
        elseif take("sellPack") then
            -- the bag, to pick what to sell: the next sell item, or B (done)
            wait_menu()
            local at, s = nil, nil
            if selling then at, s = next_sell() end
            if s and r(A.pocket) ~= 0 and pocketTries < 4 then
                pocketTries = pocketTries + 1
                -- (another pocket: back towards ITEMS - Left held until the
                -- pocket changes, up to 3 times; one lost tap left the bag
                -- sitting until the stall watchdog backed out and nothing
                -- was sold: audit, 2026-11-15)
                local p0 = r(A.pocket)
                for _ = 1, 3 do
                    if hold_until("Left", function() return r(A.pocket) ~= p0 or H.sellPack ~= nil end, 30) then break end
                    frames(10)
                end
            elseif s and r(A.pocket) == 0 and list_to(at) then
                tried[s[1]] = (tried[s[1]] or 0) + 1
                sellCur = {s[1], s[2], D.prices[s[1]][1]}
                -- (A held until the game takes it - "How many?" opens, or
                -- "can't buy that" waits for a button - up to 3 times, as in
                -- the BUY list: right after the cursor moved a short tap can
                -- be missed, and the Big Mushroom stayed unsold: audit,
                -- 2026-11-15)
                frames(6)
                local ok = false
                for _ = 1, 3 do
                    if hold_until("A", function() return H.qty ~= nil or H.sellPack ~= nil or ButtonWait.waiting() end, 30) then ok = true; break end
                    frames(10)
                end
                if not ok then
                    say("(The bag didn't take A on the item to sell - backing out of it.)")
                    sellCur = nil
                    press("B")                    -- out of the bag ("Anything else?")
                end
            else
                sellCur = nil
                press("B")                        -- out of the bag ("Anything else?")
            end
            n = n + 40
        elseif selling and take("qty") then
            -- "How many?" for selling: all of it (the box's most = what the bag has)
            frames(6)
            H.sellQtyDone = nil                   -- (a B on an earlier box set it)
            local most = r(A.haveQty)
            if sellCur and most >= 1 and most <= 99 then sellCur[2] = most end
            -- (the item the game picked - wCurItem D106 - must be the one we
            -- meant: a PP Up costs what a Star Piece does; review, 2026-11-14)
            if sellCur and r(0xD106) ~= sellCur[1] then
                say("(The bag picked another item than the one to sell - backing out.)")
                sellCur = nil
            end
            if sellCur and qty_to(sellCur[2], sellCur[2]) then
                local ok = false
                for _ = 1, 3 do
                    if hold_until("A", function() return H.sellQtyDone ~= nil or qty_gone() end, 40) then ok = true; break end
                    frames(10)
                end
                H.sellQtyDone = nil
                if ok then sell_confirm() else say("(The quantity box didn't take A.)") end
            else
                sellCur = nil
                hold_until("B", function() return false end, 10)
            end
            n = n + 30
        elseif take("qty") then
            frames(6)
            if current and qty_to(current[2]) then
                -- A, held until the game takes it: the box goes and "That
                -- will be $X." starts (an A then only hurries that text)
                local ok = false
                for _ = 1, 3 do
                    if hold_until("A", function() return H.confirm ~= nil or qty_gone() end, 40) then ok = true; break end
                    frames(10)
                end
                if not ok then say("(The quantity box didn't take A.)") end
            else
                hold_until("B", function() return false end, 10)
            end
            n = n + 30
        elseif take("confirm") then
            confirm()
            n = n + 30
        elseif ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "A")
        elseif yesNoFor(Screen.yes_no_waiting()) > 120 then
            -- (watchdog: a YES/NO up 2 seconds and nobody answered it)
            say("(A YES/NO was left waiting - " .. Screen.text() .. " - answering it.)")
            if current then confirm() elseif sellCur then sell_confirm() else Screen.answer(false, press) end
            n = n + 30
        elseif menuFor(Screen.menu_waiting() and not Screen.yes_no()) > 360 then
            -- (watchdog: some menu waiting 6 seconds with nothing done: back out)
            say("(A menu was left waiting - " .. Screen.text() .. " - pressing B.)")
            press("B")
            n = n + 30
        elseif seenMenu and not quitting and emu.framecount() - lastHook > 360 then
            -- (watchdog: a Mart screen - the list, the bag - 6 seconds with no
            -- hook and nothing done; Screen.menu_waiting doesn't see the
            -- scrolling list: back out towards QUIT)
            say("(The Mart's menu sat 6 seconds - " .. Screen.text() .. " - pressing B.)")
            -- (a stalled BUY list: nothing more bought this visit - the next
            -- top menu QUITs; the next Center visit tries again)
            current = nil; sellCur = nil
            if not selling then planned = true; todo = {} end
            press("B")
            lastHook = emu.framecount()
            n = n + 30
        else
            emu.frameadvance()
            n = n + 1
            if not State.script_running() then
                ended = ended + 1
                if ended > 30 and (quitting or (not seenMenu and n > 300) or n > 60 * 30) then break end
            else
                ended = 0
            end
        end
    end
    -- (still in the clerk's script - a menu or the goodbye text: B until
    -- it's over. B is QUIT in BUY/SELL/QUIT, leaves the list and the bag,
    -- cancels "How many?", says NO; never buys anything)
    if seenMenu and not quitting then
        say("(Left the Mart's menus without QUIT - " .. Screen.text() .. " - backing out.)")
        for _ = 1, 3 do press("B"); frames(20) end
    end
    for _ = 1, 20 do
        if not State.script_running() or State.in_battle() then break end
        if ButtonWait.waiting() then ButtonWait.advance(press, "B") else press("B"); frames(20) end
    end
    if State.script_running() then say("(The Mart's script is still running after backing out - " .. Screen.text() .. ")") end
    frames(10)
    -- What changed, for the log.
    local after, money1 = bag_now(), State.money()
    local got = {}
    local ids = {}
    for id in pairs(after) do if type(id) == "number" then ids[#ids + 1] = id end end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local d = (after[id] or 0) - (before[id] or 0)
        if d > 0 then got[#got + 1] = {id, d} end
    end
    -- (what went: the sell items the bag has fewer of; the money they
    -- brought = the money when back from SELL)
    local itemsAfter, sold = items_now(), {}
    local sids = {}
    for id in pairs(sellSet) do sids[#sids + 1] = id end
    table.sort(sids)
    for _, id in ipairs(sids) do
        local d = (itemsBefore[id] or 0) - (itemsAfter[id] or 0)
        if d > 0 then sold[#sold + 1] = {id, d} end
    end
    if selling then moneySold = money1 end
    moneySold = moneySold or money0
    if #sold > 0 then
        -- (the berries' share left out of the line: quiet - RULES.sellAlong)
        local loud, quietMoney = {}, 0
        for _, s in ipairs(sold) do
            if quiet[s[1]] and not loudSet[s[1]] then
                local p = D.prices[s[1]]
                quietMoney = quietMoney + s[2] * (((p and p[1]) or 0) // 2)
            else
                loud[#loud + 1] = s
            end
        end
        if #loud > 0 then
            say(string.format("Sold %s for $%d - $%d now.", M.describe(loud), moneySold - money0 - quietMoney, moneySold))
        end
        if M.on_sold then
            local each = {}
            for _, s in ipairs(sold) do
                local p = D.prices[s[1]]
                each[#each + 1] = {id = s[1], name = D.items[s[1]], qty = s[2], money = s[2] * (((p and p[1]) or 0) // 2)}
            end
            pcall(M.on_sold, each, moneySold - money0)
        end
    end
    if #got > 0 then
        say(string.format("Bought %s for $%d - $%d left.", M.describe(got), moneySold - money1, money1))
    end
    return got, sold
end


-- Its ROM hooks only while it's in use (the "Mart" hook group - data/memory.lua;
-- the speed check, 2026-11-11: always-on hooks slowed BizHawk's core ~10x).
-- Wrapped here, before anything keeps its own copy of these.
for _, name in ipairs({"buy"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("Mart", f, ...) end
        return f(...)
    end
end

return M
