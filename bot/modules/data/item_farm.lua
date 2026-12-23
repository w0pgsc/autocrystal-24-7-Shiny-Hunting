-- item_farm.lua (lives in modules/data/)
-- Money from what wild Pokemon hold. The bot catches a regular
-- wild one ONLY for an item worth it, takes the item off it, releases it at the PC and sells the item
-- at a Mart. This file: the decision (M.decide), what an item fetches
-- (M.held_value), and the TAKE (M.take_item). The catch itself is the
-- walker's (data/walker.lua M.item_catch / M.on_item_catch), the release
-- data/pc.lua's ({op = "release"} job), the selling data/mart.lua's.
--
-- The TAKE is the user bot's tested routine (wild.lua take_item_from_lead,
-- used after every Thief steal and at startup): START > POKEMON > the
-- Pokemon > ITEM > TAKE, then B out of every menu, checked against the
-- Pokemon's held item in RAM afterwards and tried once more if it's still
-- there.
-- GIVE / TAKE (mon_menu.asm GiveTakeItemMenuData): GIVE is row 1 and the
-- default, TAKE row 2 - A only with the cursor on row 2 (wMenuCursorY, and
-- the word under the cursor on screen when it can be read). GIVE would open
-- the bag; a stray YES/NO ("switch items?") is answered NO.

local M = {}

local Screen = require("data.screen")
local C = require("data.collection")
local State, ButtonWait, Bag, PC, D
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (pokecrystal11.sym - the same in 1.0's)
local HOOKS = {
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2
    partyMenu = rom(0x14, 0x4457),    -- PartyMenuSelect
    monSub = rom(0x09, 0x4D19),       -- MonSubmenu: (field moves) STATS / SWITCH / ITEM / CANCEL
    giveTake = rom(0x04, 0x6B60),     -- GiveTakePartyMonItem: ITEM picked, GIVE / TAKE coming up
    takeItem = rom(0x04, 0x6C60),     -- TakePartyItem: TAKE picked
}
local A = {
    menuY = 0xCFA9,                   -- wMenuCursorY
    menuItems = 0xD03E,               -- wMenuItemsList (START menu)
    monSubCount = 0xD1EA, monSubItems = 0xD1EB,
    party = 0xDCDF, partyLen = 0x30,  -- wPartyMon1: species, then the held item
    numItems = 0xD892,                -- wNumItems: the Items pocket (20 slots), id + count each
}
local STARTMENU_POKEMON = 1
local MONMENU_ITEM = 17               -- MONMENUITEM_ITEM (constants/menu_constants.asm)
local TAKE_ROW = 2
M.POCKET_SLOTS = 20                   -- MAX_ITEMS

local H = {}

-- battleData: modules/data/battle_data.lua (prices, item names) - read
-- with require if not given.
function M.setup(state, buttonWait, mem, bag, pc, logger, battleData)
    State, ButtonWait, Bag, PC = state, buttonWait, bag, pc
    D = battleData
    if not D then
        local ok, d = pcall(require, "data.battle_data")
        if ok then D = d end
    end
    M._mem = mem
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "ItemFarm " .. name, nil, "ItemFarm")
        end
    end
end

local function r(a) return State.read8(a) end
local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function take(name) local f = H[name]; H[name] = nil; return f ~= nil end

-- ------------------------------------------------------------ what it's worth

-- (the game's spelling where the constant's name loses it)
local SPELLED = {TINYMUSHROOM = "TinyMushroom", KINGS_ROCK = "King's Rock", BRIGHTPOWDER = "BrightPowder",
    SILVERPOWDER = "SilverPowder", NEVERMELTICE = "NeverMeltIce", TWISTEDSPOON = "TwistedSpoon",
    BLACKGLASSES = "BlackGlasses", SLOWPOKETAIL = "SlowpokeTail", MIRACLEBERRY = "MiracleBerry",
    PSNCUREBERRY = "PSNCureBerry", PRZCUREBERRY = "PRZCureBerry", MYSTERYBERRY = "MysteryBerry", BLACKBELT_I = "Black Belt"}
function M.item_name(id)
    local n = D and D.items and D.items[id] or ("item #" .. tostring(id))
    if SPELLED[n] then return SPELLED[n] end
    return (n:gsub("_", " "):lower():gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

-- "a Big Mushroom", "an Everstone"
local function a_name(name) return (name:match("^[AEIOUaeiou]") and "an " or "a ") .. name end
M.a_name = a_name

-- What the item fetches at a Mart: half its price (engine/items/buy_sell_toss.asm
-- Sell_HalvePrice), from ItemAttributes (battle_data's prices). 0: it can't
-- be sold - a key item, no price, or one of the game's unused ITEM_xx
-- ($9999 - 39321 - as their price).
function M.held_value(id)
    local p = D and D.prices and D.prices[id]
    if not p then return 0 end
    local price, pocket = p[1], p[2]
    local name = D.items and D.items[id] or ""
    if not price or price <= 0 or price >= 39321 or pocket == "KEY_ITEM" or name:match("^ITEM_") then return 0 end
    return price // 2
end

-- The rule: catch a regular wild one for its item
-- when what the item sells for, less the balls a catch costs, is clearly
-- more than nothing - M.MIN_PROFIT - (a Big Mushroom $2,500 - 3 Poke Balls
-- $600: yes; a TinyMushroom $250: no) - or when it helps one of the team's
-- fighters more than what the team holds (data/held.lua) and there's none
-- in the bag.
M.BALL_PRICE = 200        -- a Poke Ball
M.EXPECTED_BALLS = 3      -- balls a regular low-level catch takes, about (the catcher weakens it)
M.MIN_PROFIT = 1000       -- "clearly positive": the walk to the PC and the Mart costs time too
M.MIN_TEAM_GAIN = 0.03    -- a held item for a fighter: at least this gain (a +1% berry isn't worth 3 balls)

-- Whether item would go to one of the fighters: held.plan with one more of
-- it in the bag gives it to someone (an empty hand, or M.MIN_GAIN better than
-- what they hold). mons, bagItems: as held.plan takes them. Returns the gain,
-- the party slot and why - or nil (none of it is useful, or the bag has one
-- already: that one's given first).
function M.helps_team(item, mons, bagItems, held)
    if not (held and held.plan and mons and #mons > 0) then return nil end
    if bagItems and (bagItems[item] or 0) > 0 then return nil end
    local bag = {}
    for id, n in pairs(bagItems or {}) do bag[id] = n end
    bag[item] = 1
    local ok, plan = pcall(held.plan, mons, bag)
    if not ok or type(plan) ~= "table" then return nil end
    for _, c in ipairs(plan) do
        if c.id == item then return c.gain, c.i, c.why end
    end
    return nil
end

-- decide(species, item, level, ctx) -> true / false, and why - for
-- Walker.item_catch (play wires it: species and level are in its log, the
-- rule doesn't use them). ctx (all optional):
--   ballPrice (M.BALL_PRICE), balls (M.EXPECTED_BALLS), minProfit (M.MIN_PROFIT);
--   held, mons, bagItems: for M.helps_team (data/held.lua, the fighters,
--     the Items pocket {[id] = count});
--   ballsLeft: balls in the bag - none: never (handle_shiny would only run);
--   roomFor: false when the caught one would have nowhere to go (party and
--     box full).
-- why, on yes: "a Big Mushroom (sells for $2500)" - the walker's log line
-- says "A wild Paras (Lv 9) holding <why> - catching it for the item."
function M.decide(species, item, level, ctx)
    ctx = ctx or {}
    if not item or item == 0 then return false, "holds nothing" end
    local name = M.item_name(item)
    -- (balls kept back for shinies - a regular one for its item never takes
    -- the last ones; review, 2026-11-14)
    if ctx.ballsLeft ~= nil and ctx.ballsLeft < (ctx.reserve or 0) + (ctx.balls or M.EXPECTED_BALLS) then return false, "balls kept for shinies" end
    if ctx.roomFor == false then return false, "nowhere to put it (party and box full)" end
    -- (the item can't be taken with the Items pocket full: no catch)
    if ctx.itemRoom == false then return false, "no room in the Items pocket" end
    local value = M.held_value(item)
    local cost = (ctx.ballPrice or M.BALL_PRICE) * (ctx.balls or M.EXPECTED_BALLS)
    if value - cost >= (ctx.minProfit or M.MIN_PROFIT) then
        return true, string.format("%s (sells for $%d)", a_name(name), value)
    end
    local gain, slot, why = M.helps_team(item, ctx.mons, ctx.bagItems, ctx.held)
    -- (worth the balls for the team: a clear gain only - a +1% berry isn't)
    if gain and gain < M.MIN_TEAM_GAIN then gain = nil end
    if gain then
        local who = ""
        local m = nil
        for _, e in ipairs(ctx.mons or {}) do if e.i == slot then m = e.mon end end
        if m and ctx.names then who = " for " .. (ctx.names[m.species] or ("#" .. m.species)) end
        return true, string.format("%s (to hold%s: %s, +%d%%)", a_name(name), who, tostring(why), math.floor(gain * 100 + 0.5))
    end
    return false, string.format("%s sells for $%d - not worth %d balls ($%d)", a_name(name), value, ctx.balls or M.EXPECTED_BALLS, cost)
end

-- ------------------------------------------------------------ the TAKE

-- What party member slot (1-based) holds.
function M.party_item(slot) return r(A.party + (slot - 1) * A.partyLen + 1) end

-- Room in the Items pocket for one of id: it's there with under 99, or a
-- slot is free.
function M.room_for(id)
    local n = r(A.numItems)
    if n > M.POCKET_SLOTS then return true end      -- (doesn't read right: let the game say)
    for i = 0, n - 1 do
        if r(A.numItems + 1 + i * 2) == id then return r(A.numItems + 2 + i * 2) < 99 end
    end
    return n < M.POCKET_SLOTS
end

local function wait_menu(n)
    for _ = 1, n or 180 do
        if Screen.menu_waiting() then return true end
        emu.frameadvance()
    end
    return false
end

-- A standard menu's cursor to row y (data/pc.lua's): press, then wait for it to move.
local function cursor_to(y)
    for _ = 1, 15 do
        local cy = r(A.menuY)
        if cy == y then return true end
        press(cy < y and "Down" or "Up")
        for _ = 1, 15 do if r(A.menuY) ~= cy then break end; emu.frameadvance() end
    end
    return r(A.menuY) == y
end

-- Which party slot: a number, or a fingerprint (data/pc.lua's) found in the party.
local function slot_of(who)
    if type(who) == "number" then return who end
    for i, m in ipairs(C.party()) do
        if (PC and PC.fingerprint and PC.fingerprint(m) == who) or m.fp == who then return i end
    end
    return nil
end

-- One trip through the menus. Returns what the screen said after TAKE.
local function take_once(slot, say)
    for k in pairs(H) do H[k] = nil end
    local phase, closing, closed, said = "pick", false, false, nil
    local menuFor = Screen.watch()
    -- (Start again until the START menu opens - data/pc.lua's lesson: one
    -- pressed while the last menu was still closing is ignored)
    -- (a script running - a phone call ringing as the PC closed - takes no
    -- Start at all: sat out first, its text moved on with B, as the walker
    -- does; every try twice without it was the 2026-11-23 replay's miss)
    local function sit_out()
        local n = 0
        while State.script_running() and not State.in_battle() and n < 60 * 30 do
            n = n + ButtonWait.advance(press, "B")
        end
    end
    local opened = false
    for _ = 1, 5 do
        sit_out()
        frames(10)
        H.startMenu = nil
        press("Start")
        for _ = 1, 90 do if H.startMenu then opened = true; break end; emu.frameadvance() end
        if opened then break end
    end
    if not opened then return "the START menu didn't open" end
    local n = 0
    while n < 60 * 90 do
        if take("menuClosed") then closed = true; break
        elseif take("startMenu") then
            wait_menu()
            local row = nil
            for k = 1, math.min(r(A.menuItems), 10) do if r(A.menuItems + k) == STARTMENU_POKEMON then row = k end end
            if closing or not row then closing = true; press("B")
            else H.partyMenu = nil; cursor_to(row); press("A") end
            n = n + 30
        elseif take("partyMenu") then
            -- (the list's deaf first frames - order_party's lesson, and the
            -- user bot's lost A on the lead)
            frames(15)
            wait_menu()
            if phase == "pick" and not closing then
                local ok = false
                for _ = 1, 4 do
                    cursor_to(slot)
                    if r(A.menuY) ~= slot then break end
                    H.monSub = nil
                    press("A")
                    for _ = 1, 60 do if H.monSub then ok = true; break end; emu.frameadvance() end
                    if ok then break end
                    wait_menu()
                end
                if ok then phase = "sub"
                else said = said or "the party list didn't take A"; closing = true; press("B") end
            else
                closing = true; press("B")          -- (done: out of the party list)
            end
            n = n + 30
        elseif take("monSub") then
            wait_menu()
            local row = nil
            for k = 1, math.min(r(A.monSubCount), 8) do if r(A.monSubItems + k - 1) == MONMENU_ITEM then row = k end end
            if phase == "sub" and row then
                H.giveTake = nil
                cursor_to(row); press("A")          -- ITEM
                phase = "givetake"
            else
                if phase == "sub" then said = "no ITEM in its menu (holding mail?)"; closing = true; phase = "done" end
                press("B")
            end
            n = n + 30
        elseif take("giveTake") then
            -- GIVE / TAKE: TAKE (row 2) only - checked in RAM, and on the
            -- screen when the word can be read
            frames(4)
            wait_menu()
            local ok = phase == "givetake" and cursor_to(TAKE_ROW) and r(A.menuY) == TAKE_ROW
            local cur = ok and Screen.cursor() or nil
            if cur and cur.word ~= "" and cur.word:upper() ~= "TAKE" then ok = false end
            if ok then
                H.takeItem = nil
                press("A")
                phase = "took"
            else
                said = said or "couldn't get the cursor onto TAKE"
                closing = true
                press("B")
            end
            n = n + 30
        elseif Screen.yes_no_waiting() then
            -- (only GIVE asks anything - "switch items?" - never wanted: NO)
            say("(A YES/NO while taking an item - " .. Screen.text() .. " - answering NO.)")
            Screen.answer(false, press)
            closing = true
            n = n + 20
        elseif ButtonWait.waiting() then
            -- "Took X from Y." / "isn't holding anything." / "Item storage
            -- space full." - B (an A too many opens someone's menu)
            if phase == "took" and not said then
                said = Screen.text()
                phase = "done"
            end
            n = n + ButtonWait.advance(press, "B")
        elseif menuFor(Screen.menu_waiting()) > 360 then
            say("(A menu was left waiting in the party - " .. Screen.text() .. " - pressing B.)")
            press("B")
            closing = true
            n = n + 20
        else
            emu.frameadvance()
            n = n + 1
        end
    end
    if not closed then for _ = 1, 4 do press("B"); frames(20) end end
    -- (the START menu's script ends a few frames after it closes: out only
    -- once it has - a menu straight after took it for a phone call; 2026-11-16)
    for _ = 1, 120 do
        if not State.script_running() then break end
        emu.frameadvance()
    end
    return said
end

-- Take what party member `who` (slot 1-6, or its fingerprint) holds, into
-- the bag. Standing in the overworld. Returns ok, why, item: ok - it holds
-- nothing now; item - what was taken (nil: it held nothing to begin with).
function M.take_item(who, opts)
    opts = opts or {}
    local say = opts.say or log
    if State.in_battle and State.in_battle() then return false, "in a battle" end
    local slot = slot_of(who)
    local party = C.party()
    if not slot or not party[slot] then return false, "not in the party" end
    if party[slot].egg then return false, "an egg holds nothing" end
    local item = M.party_item(slot)
    if item == 0 then return true, "it holds nothing", nil end
    local pname = (opts.names and opts.names[party[slot].species]) or ("#" .. party[slot].species)
    local iname = M.item_name(item)
    if not M.room_for(item) then
        say(string.format("(No room in the bag for %s's %s - the Items pocket is full.)", pname, iname))
        return false, "the bag is full"
    end
    for attempt = 1, 2 do
        local screen = take_once(slot, say)
        if M.party_item(slot) == 0 then
            say(string.format("Took the %s from %s.", iname, pname))
            return true, "taken", item
        end
        if screen and screen:lower():match("storage") then
            say(string.format("(Couldn't take %s's %s: the bag is full.)", pname, iname))
            return false, "the bag is full"
        end
        if attempt == 1 then
            say(string.format("(%s still holds the %s after the menus%s - trying once more.)", pname, iname,
                screen and (" - " .. screen) or ""))
            for _ = 1, 4 do press("B"); frames(20) end
        end
    end
    say(string.format("(Couldn't take the %s from %s - it keeps it.)", iname, pname))
    return false, "still holding it"
end

-- Its ROM hooks only while it's in use (the "ItemFarm" hook group -
-- data/memory.lua; the speed rule, 2026-11-11).
do
    local f = M.take_item
    M.take_item = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("ItemFarm", f, ...) end
        return f(...)
    end
end

return M
