-- game_corner.lua (lives in modules/data/)
-- The Goldenrod Game Corner, the way a player uses it - never the slots:
--   M.buy_coins(n, opts)   the coin clerk at 3,2 (GameCornerCoinVendorScript,
--                          engine/events/std_scripts.asm): 50 coins for
--                          ¥1000 or 500 for ¥10000, until the Coin Case
--                          holds n - in 500s, the rest in 50s - and only if
--                          the money stays over the Mart's floor;
--   M.buy_prize(name, opts) the prize counter at 18,2
--                          (GoldenrodGameCornerPrizeMonVendorScript): ABRA
--                          100 Lv 5, CUBONE 800 Lv 15, WOBBUFFET 1500 Lv 15 -
--                          the row, "CUBONE. Is that right?" YES, the
--                          Pokedex entry the first time (special
--                          GameCornerPrizeMonCheckDex), the nickname NO,
--                          then out of the menu (it opens again after each);
--   M.buy_tm(name, opts)   the TM counter at 16,2 (TM25 Thunder, TM14
--                          Blizzard, TM38 Fire Blast, 5500 coins each) - only
--                          when opts.decide (default M.tm_upgrade) says it's
--                          a big upgrade for a specialist now;
--   M.tm_upgrade(name)     tms.lua's rule at the one-copy bar: a current
--                          specialist in the party (M.specialists - not the
--                          starter) gains M.TM_MIN_GAIN (40%) or more;
--   M.tm_errand(opts)      play's errand: the best such TM, one a trip, and
--                          after a failure not again for M.TM_RETRY.
-- The prizes are one-time Pokemon: soft-reset for a shiny, each one - data/soft_reset.lua's "prize" kind calls buy_coins
-- once, saves, then buy_prize each time; a reset gives the coins and the
-- money back with everything else.
--
-- Each vendor's list is recognised by the game's own routine for its coin
-- box (DisplayCoinCaseBalance / DisplayMoneyAndCoinBalance run right before
-- each list - ROM hooks in the "GameCorner" group, on only while these run)
-- and the row by the word next to the cursor; B is the way out of
-- everything (CANCEL on a list, NO on a YES/NO), and every drive has a frame
-- limit, logging what's on screen when it gives up. Button presses and RAM
-- reads only (the stream's rules).
-- Facts from pret/pokecrystal maps/GoldenrodGameCorner.asm,
-- engine/events/std_scripts.asm, engine/events/money.asm (coins are 2 bytes,
-- high first - bigdw), data/text/std_text.asm; addresses from
-- pokecrystal11.sym (Crystal 1.0 and 1.1 share them).

local M = {}

local Screen = require("data.screen")
local State, Story, ButtonWait, World, Walker
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
local HOOKS = {
    coinBox = rom(0x09, 0x4B25),      -- DisplayCoinCaseBalance: the prize and TM counters' lists
    moneyBox = rom(0x09, 0x4B4E),     -- DisplayMoneyAndCoinBalance: the coin clerk's list
    checkDex = rom(0x03, 0x4230),     -- GameCornerPrizeMonCheckDex: the prize's Pokedex check
    givePoke = rom(0x03, 0x6277),     -- GivePoke: the prize handed over
}
M.HOOKS = HOOKS
local A = {
    coins = 0xD855,                   -- wCoins: 2 bytes, high first
    money = 0xD84E,                   -- wMoney: 3 bytes, high first
    numKeyItems = 0xD8BC, keyItems = 0xD8BD,
    tmsHms = 0xD859,                  -- wTMsHMs: a count per TM/HM
    partyCount = 0xDCD7,
    menuY = 0xCFA9,                   -- wMenuCursorY
}
M.A = A

M.MAP = "GoldenrodGameCorner"
M.COIN_CASE = 0x36                    -- COIN_CASE: a key item (data/items/attributes.asm)
M.MAX_COINS = 9999
M.COIN_PRICE = 20                     -- ¥ a coin (50 for ¥1000, 500 for ¥10000)
M.TM_MIN_GAIN = 0.40                  -- tms.lua's M.ONE_COPY: "a big upgrade"
M.DRIVE_FRAMES = 60 * 120             -- the longest one talk may take
M.FLOOR = 500                         -- the Mart's floor, when play hasn't set M.mart
M.mart = nil                          -- data/mart.lua (play sets it): its RULES.floor
M.tms = nil                           -- data/tms.lua (play sets it): fighters, party, plan
-- () -> the team's current specialists, a list of mons with .fp
-- (Teamer.current.specialists - play sets it). Only they count for a TM; unset,
-- tms.lua's fighters with the "specialist" role.
M.specialists = nil
-- A failed TM errand isn't tried again for this long (review, 2026-11-15:
-- the coins bought before a failed TM counter talk stay in the case, so the
-- money gate passes for free - every new hunt spot walked to Goldenrod and
-- back). Like items.lua's SHOP_RETRY; in memory only (a relaunch tries again).
M.TM_RETRY = 24 * 3600
M.clock = os.time                     -- (tests set a stand-in)
local tmFailedAt = nil                -- M.clock() of the last failed TM errand

-- The clerks (object_events at 3,2, 16,2 and 18,2 - behind the counter;
-- World.talk_spots finds the tile below it, 3,4 and so on).
M.VENDORS = {
    coins = {script = "GoldenrodGameCornerCoinVendorScript", x = 3, y = 2},
    tm = {script = "GoldenrodGameCornerTMVendorScript", x = 16, y = 2},
    prize = {script = "GoldenrodGameCornerPrizeMonVendorScript", x = 18, y = 2},
}
-- The lists' rows, in the game's order (the menu data's "db" lines; CANCEL
-- last). word: the text right of the cursor must start with it.
M.COIN_ROWS = {
    {coins = 50, price = 1000, word = "^50%s*:"},
    {coins = 500, price = 10000, word = "^500%s*:"},
}
M.COIN_CANCEL = 3
M.PRIZE_ROWS = {
    {name = "ABRA", species = 63, coins = 100, level = 5},
    {name = "CUBONE", species = 104, coins = 800, level = 15},
    {name = "WOBBUFFET", species = 202, coins = 1500, level = 15},
}
-- Celadon's (Kanto, 2026-12-07 - CeladonGameCornerPrizeRoom.asm): the same
-- std coin clerk (CeladonGameCorner 5,2) and the same menus and specials;
-- the Pokemon counter is a sign at 4,1 (bg_event: read from 4,2 facing up).
-- Its question: "OK, so you wanted / a PORYGON?"
M.CELADON_PRIZE_ROWS = {
    {name = "PIKACHU", species = 25, coins = 2222, level = 25},
    {name = "PORYGON", species = 137, coins = 5555, level = 15},
    {name = "LARVITAR", species = 246, coins = 8888, level = 40},
}
-- The corners, by the prize counter's map (soft_reset PRIZES' map): where
-- the coins are bought, where the prizes are, their rows.
M.CORNERS = {
    GoldenrodGameCorner = {coinsMap = "GoldenrodGameCorner", coins = "coins",
        prizeMap = "GoldenrodGameCorner", prize = "prize", rows = M.PRIZE_ROWS},
    CeladonGameCornerPrizeRoom = {coinsMap = "CeladonGameCorner", coins = "celadonCoins",
        prizeMap = "CeladonGameCornerPrizeRoom", prize = "celadonPrize", rows = M.CELADON_PRIZE_ROWS},
}
M.VENDORS.celadonCoins = {map = "CeladonGameCorner", script = "CeladonGameCornerClerkScript", x = 5, y = 2}
M.VENDORS.celadonPrize = {map = "CeladonGameCornerPrizeRoom", sign = {4, 2, "Up"}}
local function corner_of(opts)
    return M.CORNERS[opts and opts.corner or M.MAP] or M.CORNERS[M.MAP]
end
M.TM_ROWS = {
    {item = "TM_THUNDER", tm = 25, label = "TM25", coins = 5500},
    {item = "TM_BLIZZARD", tm = 14, label = "TM14", coins = 5500},
    {item = "TM_FIRE_BLAST", tm = 38, label = "TM38", coins = 5500},
}

local H = {}

function M.setup(state, story, buttonWait, mem, world, walker, logger)
    State, Story, ButtonWait, World, Walker = state, story, buttonWait, world, walker
    M._mem = mem          -- (its hook group switched on around the entry points below)
    -- (without hooks - no mem - a list is any menu with a cursor that isn't a YES/NO)
    M._hooked = mem ~= nil
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "GameCorner " .. name, nil, "GameCorner")
        end
    end
end

-- Set up (play calls setup)? soft_reset.lua asks before a prize.
function M.ready() return State ~= nil and Story ~= nil and ButtonWait ~= nil end

local function r(a) return State.read8(a) end
local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end

-- ------------------------------------------------------------ reading RAM

function M.coins() return r(A.coins) * 256 + r(A.coins + 1) end
function M.money()
    if State.money then return State.money() end
    return r(A.money) * 65536 + r(A.money + 1) * 256 + r(A.money + 2)
end
function M.has_coin_case()
    local n = r(A.numKeyItems)
    if n > 25 then return false end    -- (MAX_KEY_ITEMS)
    for i = 0, n - 1 do if r(A.keyItems + i) == M.COIN_CASE then return true end end
    return false
end
local function party_count()
    local n = r(A.partyCount)
    return n <= 6 and n or nil         -- (more: being written - the Odd Egg's $FC)
end
function M.floor(opts)
    if opts and opts.floor then return opts.floor end
    return M.mart and M.mart.RULES and M.mart.RULES.floor or M.FLOOR
end

-- ------------------------------------------------------------ plans

-- The coins to buy so the case holds `want`: {n500, n50, coins, cost} - or
-- nil and why. In 500s, the rest in 50s (rounded up); ten 50s are one 500
-- (the same ¥20 a coin, fewer presses). have: the coins now; money: the
-- money now; floor: never under it.
function M.coin_plan(want, have, money, floor)
    floor = floor or M.FLOOR
    local need = want - have
    if need <= 0 then return {n500 = 0, n50 = 0, coins = 0, cost = 0} end
    if want > M.MAX_COINS then
        return nil, string.format("the Coin Case holds %d coins at most - %d wanted", M.MAX_COINS, want)
    end
    local n500, n50 = need // 500, (need % 500 + 49) // 50
    if n50 == 10 and have + (n500 + 1) * 500 <= M.MAX_COINS then n500, n50 = n500 + 1, 0 end
    local coins = n500 * 500 + n50 * 50
    if have + coins > M.MAX_COINS then
        -- (rounded up past the case's 9999: the last 50s can't be bought)
        return nil, string.format("%d more coins in 50s would go past the Coin Case's %d", need, M.MAX_COINS)
    end
    local cost = coins * M.COIN_PRICE
    if money - cost < floor then
        return nil, string.format("%d coins cost $%d - with $%d that's under the $%d floor (short $%d)",
            coins, cost, money, floor, cost + floor - money)
    end
    return {n500 = n500, n50 = n50, coins = coins, cost = cost}
end

local function upper(s) return tostring(s or ""):upper() end

-- A prize row by name ("Cubone", "CUBONE") or species id - in that
-- corner's list (corner: its prize map; nil: Goldenrod's).
function M.prize_row(name, corner)
    local c = M.CORNERS[corner or M.MAP] or M.CORNERS[M.MAP]
    for i, p in ipairs(c.rows) do
        if p.species == name or p.name == upper(name) then return i, p end
    end
    return nil
end

-- A TM row by item ("TM_THUNDER"), label ("TM25"), move ("THUNDER") or number.
function M.tm_row(name)
    local u = upper(name)
    for i, t in ipairs(M.TM_ROWS) do
        if t.tm == name or t.item == u or t.label == u or "TM_" .. u == t.item then return i, t end
    end
    return nil
end

-- Why a prize can't be bought now (nil: it can). spec: soft_reset.lua's
-- PRIZES entry or a prize name. Party room isn't checked here.
function M.prize_blocked(spec, opts)
    local name = type(spec) == "table" and (spec.name or spec.label) or spec
    local corner = type(spec) == "table" and spec.map or nil
    if corner and not M.CORNERS[corner] then return "no Game Corner driven at " .. tostring(corner) end
    local _, p = M.prize_row(name, corner)
    if not p then return "no " .. tostring(name) .. " at the prize counter" end
    if not M.has_coin_case() then return "no Coin Case yet (Goldenrod Underground)" end
    local _, why = M.coin_plan(p.coins, M.coins(), M.money(), M.floor(opts))
    if why then return "not enough money for the coins: " .. why end
    return nil
end

-- ------------------------------------------------------------ the TM rule

-- Is this Game Corner TM a big upgrade for a specialist in the party now?
-- tms.lua's plan for one copy of it, at M.TM_MIN_GAIN. Not while one's in the bag (tms.lua teaches that one).
-- Only the current specialists - never the starter or another job.
-- true, the plan's entry {i, gain, ...} - or false, why.
local function specialist_fps(T)
    local out = {}
    if M.specialists then
        for _, s in ipairs(M.specialists() or {}) do if s.fp then out[s.fp] = true end end
    elseif T.fighters then
        for fp, role in pairs(T.fighters() or {}) do if role == "specialist" then out[fp] = true end end
    end
    return out
end
function M.tm_upgrade(name)
    local _, t = M.tm_row(name)
    if not t then return false, "not a Game Corner TM: " .. tostring(name) end
    local T = M.tms
    if not (T and T.party and T.plan and (M.specialists or T.fighters)) then return false, "no TM rules (tms.lua) to ask" end
    if r(A.tmsHms + t.tm - 1) > 0 then return false, "one's in the bag already" end
    local specs, party = specialist_fps(T), T.party() or {}
    local mons = {}
    for i, m in ipairs(party) do if m.fp and specs[m.fp] and not m.egg then mons[#mons + 1] = {i = i, mon = m, role = "specialist"} end end
    if #mons == 0 then return false, "no specialist in the party" end
    local plan = T.plan(mons, {[t.tm] = 1}, "hold")
    local best = plan and plan[1]
    if not best then return false, "no specialist gains from it" end
    if (best.gain or 0) < M.TM_MIN_GAIN then
        return false, string.format("+%d%% for the best one - under %d%%", math.floor(best.gain * 100 + 0.5), math.floor(M.TM_MIN_GAIN * 100 + 0.5))
    end
    return true, best
end

-- ------------------------------------------------------------ driving it

-- Walk up to a clerk: M.VENDORS name; opts.walk the walker's options.
function M.go_to(which, opts)
    local c = corner_of(opts)
    which = c[which] or which
    local v = M.VENDORS[which]
    if not v then return false, "no clerk " .. tostring(which) end
    local mapName = v.map or M.MAP
    local key = World.key_of(mapName)
    if not key then return false, "no " .. mapName .. " in the map data" end
    local o = {}
    for k, val in pairs(opts and opts.walk or {}) do o[k] = val end
    o.say = o.say or (opts and opts.say) or log
    o.done = nil
    if v.sign then
        local ok, why = Walker.go({map = key, tiles = {{v.sign[1], v.sign[2], v.sign[3]}}}, o)
        if ok then Walker.face(v.sign[3]) end
        return ok, why
    end
    return Walker.go_talk(key, v.x, v.y, o)
end

-- The cursor onto `row` of the list waiting (wMenuCursorY), its word
-- checked, A - until the list is gone. true, or false and why.
local function pick(row, word)
    for _ = 1, 12 do
        local cy = r(A.menuY)
        if cy == row then break end
        press(cy < row and "Down" or "Up")
        for _ = 1, 15 do if r(A.menuY) ~= cy then break end; emu.frameadvance() end
    end
    if r(A.menuY) ~= row then return false, "couldn't get the cursor onto row " .. row end
    local c = Screen.cursor()
    local at = c and c.word or ""
    if word and not upper(at):find(word) then return false, "the cursor's on '" .. at .. "', not the row meant" end
    H.coinBox, H.moneyBox = nil, nil
    for _ = 1, 3 do
        press("A")
        for _ = 1, 40 do
            if not Screen.menu_waiting() then return true end
            emu.frameadvance()
        end
    end
    return false, "the list didn't take A"
end

-- A clerk's script to its end. v.list(text) -> row, word (or nil: B, out
-- of the list); v.yes_no(text) -> true/false. Text boxes go on with A.
-- Returns what the boxes said (for the reasons), and why it gave up (nil:
-- the script ended).
local function drive(v, say)
    local said, n, idle = {}, 0, 0
    local menuFor = Screen.watch()
    local lastText = nil
    while n < M.DRIVE_FRAMES do
        if State.in_battle() then return said, "a battle started" end
        if Screen.yes_no_waiting() then
            local text = Screen.text()
            said[#said + 1] = text
            if not require("data.nickname").answer_question(text, press, frames, say) then
                Screen.answer(v.yes_no(text) == true, press)
            end
            n = n + 15
        elseif Screen.menu_waiting() and (H.coinBox or H.moneyBox or not M._hooked) and Screen.cursor() then
            local text = Screen.text()
            local row, word = v.list(text)
            if row then
                local ok, why = pick(row, word)
                if not ok then
                    say("(The Game Corner's list: " .. why .. " - " .. text .. " - backing out.)")
                    v.failed = why
                    H.coinBox, H.moneyBox = nil, nil
                    press("B")
                end
            else
                H.coinBox, H.moneyBox = nil, nil
                press("B")                    -- (CANCEL: B on a vertical menu - Script_verticalmenu's 0)
            end
            n = n + 30
        elseif ButtonWait.waiting() then
            local text = Screen.text()
            if text ~= lastText then said[#said + 1] = text; lastText = text end
            n = n + ButtonWait.advance(press, "A")
            idle = 0
        elseif menuFor(Screen.menu_waiting()) > 360 then
            -- (watchdog: some other menu waiting 6 seconds: back out, say what)
            say("(A menu was left waiting at the Game Corner - " .. Screen.text() .. " - pressing B.)")
            press("B")
            n = n + 10
        else
            emu.frameadvance()
            n = n + 1
            if not State.script_running() then
                idle = idle + 1
                if idle > 30 then return said, nil end
            else
                idle = 0
            end
        end
    end
    -- (out of time: B until the script's over - B never buys anything)
    local text = Screen.text()
    for _ = 1, 20 do
        if not State.script_running() then break end
        if ButtonWait.waiting() then ButtonWait.advance(press, "B") else press("B"); frames(20) end
    end
    return said, "the clerk's script ran too long (" .. text .. ")"
end

-- Talk to a clerk with a driver: walks there (opts.walk), A, drive.
local function visit(which, v, opts)
    local say = opts.say or log
    local o = {}
    for k, val in pairs(opts.walk or {}) do o[k] = val end
    o.say = o.say or say
    o.done = nil
    local said, gaveUp = {}, nil
    local ran = false
    o.script = function()
        ran = true
        local s, g = drive(v, say)
        for _, t in ipairs(s) do said[#said + 1] = t end
        gaveUp = gaveUp or g
    end
    for k in pairs(H) do H[k] = nil end
    local c = corner_of(opts)
    local vend = M.VENDORS[c[which] or which]
    if vend.sign then
        -- (a counter sign: stand there facing it, A, drive the script)
        local okG, whyG = M.go_to(which, opts)
        if not okG then return false, whyG or "couldn't get to the counter", said end
        frames(10)
        press("A")
        for _ = 1, 60 do if State.script_running() then break end; emu.frameadvance() end
        if not State.script_running() then return false, "the counter's script didn't start", said end
        o.script()
        return true, gaveUp, said
    end
    local ok, why = Story.talk_to(vend.map or M.MAP, vend.script, o)
    if not ok then return false, why or "couldn't talk to the clerk", said end
    if not ran then return false, "the clerk's script didn't start", said end
    return true, gaveUp, said
end

-- What the clerk said last, for a reason ("Sorry! You need / more coins.").
local function last_words(said)
    for k = #said, 1, -1 do
        local t = said[k]
        if t:lower():find("sorry", 1, true) or t:lower():find("don't have", 1, true) or t:lower():find("full", 1, true) then return t end
    end
    return said[#said] or "nothing"
end

-- Buy coins until the Coin Case holds n (what's there counts): in 500s,
-- the rest in 50s, never under the floor (opts.floor, else the Mart's).
-- opts: say, walk, floor. true, {bought, cost} - or false and why.
function M.buy_coins(n, opts)
    opts = opts or {}
    local say = opts.say or log
    if not M.has_coin_case() then return false, "no Coin Case yet (Goldenrod Underground)" end
    local have, money0 = M.coins(), M.money()
    if have >= n then return true, {bought = 0, cost = 0} end
    local floor = M.floor(opts)
    local plan, why = M.coin_plan(n, have, money0, floor)
    if not plan then return false, why end
    local target = have + plan.coins
    say(string.format("Buying %d Game Corner coins for $%d (%d now, %d wanted; $%d).", plan.coins, plan.cost, have, n, money0))
    local picks, lastCoins = 0, nil
    local v = {}
    v.list = function()
        local now, money = M.coins(), M.money()
        -- (the last buy didn't add any: something's off - out)
        if lastCoins ~= nil and now == lastCoins then return nil end
        lastCoins = now
        local left = target - now
        if picks >= plan.n500 + plan.n50 + 1 then return nil end
        if left >= 500 and money - 10000 >= floor then picks = picks + 1; return 2, M.COIN_ROWS[2].word end
        if left > 0 and money - 1000 >= floor then picks = picks + 1; return 1, M.COIN_ROWS[1].word end
        return nil
    end
    v.yes_no = function(text) say("(A YES/NO at the coin clerk - " .. text .. " - NO.)"); return false end
    local ok, gaveUp = visit("coins", v, opts)
    local got, cost = M.coins() - have, money0 - M.money()
    if not ok then return false, "the coin clerk: " .. tostring(gaveUp) end
    if M.coins() < n then
        return false, string.format("only %d coins after the coin clerk (%d wanted)%s", M.coins(), n,
            (gaveUp or v.failed) and (" - " .. tostring(gaveUp or v.failed)) or "")
    end
    say(string.format("Bought %d coins for $%d - %d coins, $%d left.", got, cost, M.coins(), M.money()))
    return true, {bought = got, cost = cost}
end

-- Buy one prize Pokemon at the counter: name "ABRA"/"Cubone"/a species id.
-- Coins must be in the case already (buy_coins); a free party slot, or
-- opts.make_room() makes one. opts: say, walk, make_room. true, {species,
-- slot} (the new party member, 1-based) - or false and why. Bought once:
-- after it the list (it opens again) is left with B.
function M.buy_prize(name, opts)
    opts = opts or {}
    local say = opts.say or log
    local row, p = M.prize_row(name, opts.corner)
    if not row then return false, "no " .. tostring(name) .. " at the prize counter" end
    if not M.has_coin_case() then return false, "no Coin Case yet (Goldenrod Underground)" end
    if M.coins() < p.coins then return false, string.format("%d coins for the %s, %d in the case", p.coins, p.name, M.coins()) end
    if (party_count() or 6) >= 6 and opts.make_room then
        local okR, whyR = opts.make_room(1)
        if not okR then return false, "no room in the party for the " .. p.name .. ": " .. tostring(whyR) end
    end
    local before = party_count()
    if not before or before >= 6 then return false, "no room in the party - one slot must be free for the " .. p.name end
    local coins0 = M.coins()
    local picked, confirmed = false, false
    local v = {}
    v.list = function()
        if picked then return nil end
        picked = true
        return row, "^" .. p.name
    end
    v.yes_no = function(text)
        local t = text:lower():gsub(" / ", " ")
        if t:find("is that right", 1, true) or t:find("so you wanted", 1, true) then
            if not confirmed and upper(text):find(p.name, 1, true) then confirmed = true; return true end
            say("(The prize counter asks about something else - " .. text .. " - NO.)")
            return false
        end
        if t:find("nickname", 1, true) then return false end
        say("(A YES/NO at the prize counter - " .. text .. " - NO.)")
        return false
    end
    local ok, gaveUp, said = visit("prize", v, opts)
    if not ok then return false, "the prize counter: " .. tostring(gaveUp) end
    local now = party_count() or before
    if now <= before then
        return false, string.format("no %s from the prize counter (it said: %s)%s", p.name, last_words(said or {}),
            (gaveUp or v.failed) and (" - " .. tostring(gaveUp or v.failed)) or "")
    end
    say(string.format("Got the %s for %d coins%s - %d left.", p.name, coins0 - M.coins(), H.checkDex and " (its Pokedex entry first)" or "", M.coins()))
    return true, {species = p.species, slot = before + 1}
end

-- Buy a Game Corner TM - only when opts.decide(name, row) (default
-- M.tm_upgrade) says yes. Coins bought first if short (opts.floor holds).
-- opts: say, walk, floor, decide. true, {tm, coins, cost} - or false and why.
-- A real purchase - not soft-reset: the TM stays and so does the bill.
function M.buy_tm(name, opts)
    opts = opts or {}
    local say = opts.say or log
    local row, t = M.tm_row(name)
    if not row then return false, "not a Game Corner TM: " .. tostring(name) end
    local decide = opts.decide or M.tm_upgrade
    local yes, why = decide(t.item, t)
    if not yes then return false, "not buying " .. t.label .. ": " .. tostring(why or "the TM rule says no") end
    if not M.has_coin_case() then return false, "no Coin Case yet (Goldenrod Underground)" end
    local money0 = M.money()
    if M.coins() < t.coins then
        local okC, whyC = M.buy_coins(t.coins, opts)
        if not okC then return false, "no coins for " .. t.label .. ": " .. tostring(whyC) end
    end
    local had, coins0 = r(A.tmsHms + t.tm - 1), M.coins()
    local picked, confirmed = false, false
    local v = {}
    v.list = function()
        if picked then return nil end
        picked = true
        return row, "^" .. t.label
    end
    v.yes_no = function(text)
        if text:lower():find("is that right", 1, true) and not confirmed and upper(text):find(t.label, 1, true) then
            confirmed = true
            return true
        end
        say("(A YES/NO at the TM counter - " .. text .. " - NO.)")
        return false
    end
    local ok, gaveUp, said = visit("tm", v, opts)
    if not ok then return false, "the TM counter: " .. tostring(gaveUp) end
    if r(A.tmsHms + t.tm - 1) <= had then
        return false, string.format("no %s from the TM counter (it said: %s)%s", t.label, last_words(said or {}),
            (gaveUp or v.failed) and (" - " .. tostring(gaveUp or v.failed)) or "")
    end
    say(string.format("Bought %s for %d coins - %d coins, $%d left.", t.label, coins0 - M.coins(), M.coins(), M.money()))
    return true, {tm = t.tm, coins = coins0 - M.coins(), cost = money0 - M.money()}
end

-- The Game Corner TMs worth buying now (M.tm_upgrade), best gain first:
-- {{item, gain}, ...} - for play's errands.
function M.wanted_tms()
    local out = {}
    for _, t in ipairs(M.TM_ROWS) do
        local yes, best = M.tm_upgrade(t.item)
        if yes then out[#out + 1] = {item = t.item, gain = best.gain} end
    end
    table.sort(out, function(a, b) return a.gain > b.gain end)
    return out
end

-- Seconds until a failed TM errand may be tried again - nil: it may now.
function M.tm_retry_in()
    if not tmFailedAt then return nil end
    local left = tmFailedAt + M.TM_RETRY - M.clock()
    if left <= 0 then tmFailedAt = nil; return nil end
    return left
end

-- play's Hunt.errand: the best Game Corner TM worth buying now - one a trip,
-- only with the Coin Case and the money for its coins over the floor, and
-- not within M.TM_RETRY of a failed try (review, 2026-11-15). Any failure
-- after the rule said yes - a false from buy_tm or an error in it - starts
-- the wait. opts: say, walk, floor. true and buy_tm's info - or false, why.
function M.tm_errand(opts)
    opts = opts or {}
    local say = opts.say or log
    local left = M.tm_retry_in()
    if left then return false, string.format("a Game Corner TM failed - next try in %d min", math.ceil(left / 60)) end
    if not M.has_coin_case() then return false, "no Coin Case yet (Goldenrod Underground)" end
    -- (the money gate before tms.lua's plan: all three are 5500 coins)
    local cheapest = math.huge
    for _, t in ipairs(M.TM_ROWS) do cheapest = math.min(cheapest, t.coins) end
    local _, short = M.coin_plan(cheapest, M.coins(), M.money(), M.floor(opts))
    if short then return false, "not enough money for a Game Corner TM: " .. short end
    local want = M.wanted_tms()[1]
    if not want then return false, "no Game Corner TM is a big upgrade for a specialist now" end
    local okB, bought, info = pcall(M.buy_tm, want.item, opts)
    if okB and bought then return true, info end
    local why = okB and tostring(info) or ("went wrong: " .. tostring(bought))
    tmFailedAt = M.clock()
    local _, t = M.tm_row(want.item)
    say(string.format("(The Game Corner's %s didn't work - %s. Not trying again for %d hours.)", t.label, why, M.TM_RETRY // 3600))
    return false, why
end

-- Its ROM hooks only while it's in use (the "GameCorner" hook group -
-- data/memory.lua; always-on hooks slowed BizHawk's core ~10x). Wrapped
-- here, before anything keeps its own copy of these.
for _, name in ipairs({"buy_coins", "buy_prize", "buy_tm"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("GameCorner", f, ...) end
        return f(...)
    end
end

return M
