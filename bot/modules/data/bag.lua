-- bag.lua (lives in modules/data/)
-- Uses items from the PACK outside battle, the way a player does it: START,
-- PACK, the Items pocket, the item, USE, the POKéMON. Two uses so far:
--   * curing a status after a battle (cure_party) - poison above all: out
--     of battle it takes 1 HP every 4 steps, and in Gold/Silver/Crystal a
--     POKéMON can faint from it;
--   * potions for a lead that's low on HP (heal_lead) - the walker decides
--     when (data/walker.lua: under 30%, no Pokemon Center close by).
--
-- Which cure: the one made for that status (ANTIDOTE for poison, PARLYZ
-- HEAL, BURN HEAL, ICE HEAL, AWAKENING), else the berry for it, else a FULL
-- HEAL or MIRACLEBERRY. Never a FULL RESTORE or HEAL POWDER (it costs
-- friendship). Which item cures what comes from the game's own table
-- (StatusHealingActions, in battle_data.lua).
-- Which potion: the smallest that fills the POKéMON up, else the biggest
-- there is; never ENERGYPOWDER / ENERGY ROOT (friendship); a FULL RESTORE
-- only when it's all that's left. Amounts from the game's HealingHPAmounts.
--
-- Each menu is recognised by the game's own routine for it (ROM hooks), and
-- each choice is checked before going on: the item picked (wCurItem), the
-- POKéMON's status or HP afterwards. Anything off and it backs out with B -
-- out of battle B only ever closes a menu. Nothing in the bag for it: the
-- menus stay closed.
--
-- M.choose, M.wanted, M.lead and M.heal_choice are plain functions on
-- tables, tested offline.

local M = {}

local Screen = require("data.screen")
local D, State, ButtonWait, Names
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (pokecrystal11.sym; English Crystal 1.0 and 1.1 share them)
local HOOKS = {
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput: the START menu takes input
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2: it's closed again
    pocket0 = rom(0x04, 0x4067),      -- Pack.ItemsPocketMenu
    pocket1 = rom(0x04, 0x4198),      -- Pack.BallsPocketMenu
    pocket2 = rom(0x04, 0x40A6),      -- Pack.KeyItemsPocketMenu
    pocket3 = rom(0x04, 0x40E8),      -- Pack.TMHMPocketMenu
    submenu = rom(0x04, 0x4235),      -- Pack.build_menu: USE / GIVE / TOSS / QUIT
    partyMenu = rom(0x14, 0x4457),    -- PartyMenuSelect: "Use on which <PKMN>?"
    -- (teaching a TM/HM: the game's learn-move questions by their routines,
    -- not their text - "Delete an older move to make room" has scrolled off
    -- by the time YES/NO is up; review, 2026-11-14)
    forget = rom(0x01, 0x65D3),       -- ForgetMove: "Delete an older move to make room for X?"
    forgetList = rom(0x01, 0x65EE),   -- ForgetMove.loop: "Which move should be forgotten?" + the list
    stopLearning = rom(0x01, 0x65B5), -- LearnMove.cancel: "Stop learning X?"
}
local A = {
    menuY = 0xCFA9, menuX = 0xCFAA,
    menuItems = 0xD03E,       -- wMenuItemsList: the START menu's entries (count, then ids)
    scroll = 0xD0E4,          -- wMenuScrollPosition (the pocket's list)
    curItem = 0xD106,         -- wCurItem: what A picked in the pocket
    curPocket = 0xCF65,       -- wCurPocket: 0 Items, 1 Balls, 2 Key Items, 3 TM/HM
    numItems = 0xD892,        -- wNumItems: count, then {id, quantity} pairs
    partyCount = 0xDCD7, partySpecies = 0xDCD8, party = 0xDCDF, partyLen = 0x30,
}
local STARTMENU_PACK = 2      -- STARTMENUITEM_PACK
local EGG = 0xFD
local NEVER = {FULL_RESTORE = true, HEAL_POWDER = true}     -- (as cures)
local BITTER = {ENERGYPOWDER = true, ENERGY_ROOT = true}    -- (as potions: they cost friendship)

local H = {}       -- hook name -> the frame it last ran on
M.warned = {}      -- "species:status" already said to have no cure (said once)

function M.setup(battleData, state, buttonWait, mem, names, logger)
    D, State, ButtonWait, Names = battleData, state, buttonWait, names or {}
    M._mem = mem          -- (its hook group switched on around the entry points below)
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "Bag " .. name, nil, "Bag")
        end
    end
end

-- ------------------------------------------------------------ the choices

function M.status_name(st)
    if st & 0x07 ~= 0 then return "asleep" end
    if st & 0x08 ~= 0 then return "poisoned" end
    if st & 0x10 ~= 0 then return "burned" end
    if st & 0x20 ~= 0 then return "frozen" end
    if st & 0x40 ~= 0 then return "paralyzed" end
    return "fine"
end

function M.item_name(id)
    local n = D.items[id]
    if not n then return "item #" .. tostring(id) end
    return (n:gsub("_", " "):lower():gsub("(%a)(%w*)", function(a, b) return a:upper() .. b end))
end

-- The item to cure status st with, from bag {[id] = count}: the one made
-- for it first (the game's table lists the item before its berry), the
-- cure-alls last. nil if nothing in the bag will do.
function M.choose(st, bag)
    if st == 0 then return nil end
    local all = nil
    for _, c in ipairs(D.cures) do
        local id, mask = c[1], c[2]
        if (bag[id] or 0) > 0 and st & mask ~= 0 and not NEVER[D.items[id]] then
            if mask == 0xFF then all = all or id else return id end
        end
    end
    return all
end

-- Who needs curing: party {{species, hp, status, egg}, ...} -> the first
-- index (1-based) with a status, and its status. skip[i]: gave up on it.
function M.wanted(party, skip)
    for i, m in ipairs(party) do
        if not m.egg and m.hp > 0 and m.status ~= 0 and not (skip and skip[i]) then return i, m.status end
    end
    return nil
end

-- The party member that goes out first in the next battle: the first that
-- isn't fainted or an egg. Its index (1-based), or nil.
function M.lead(party)
    for i, m in ipairs(party) do if not m.egg and m.hp > 0 then return i end end
    return nil
end

-- The potion to give `missing` HP back with, from bag {[id] = count}: the
-- smallest that fills it up, else the biggest there is. A FULL RESTORE
-- only when nothing else is left (it's the only one that also cures).
function M.heal_choice(missing, bag)
    if missing <= 0 then return nil end
    local fill, big, restore = nil, nil, nil
    for _, h in ipairs(D.heals) do
        local id, amount = h[1], h[2]
        local n = D.items[id]
        if (bag[id] or 0) > 0 and not BITTER[n] then
            if n == "FULL_RESTORE" then restore = id
            else
                if amount >= missing and (not fill or amount < fill[2]) then fill = {id, amount} end
                if not big or amount > big[2] then big = {id, amount} end
            end
        end
    end
    return (fill and fill[1]) or (big and big[1]) or restore
end

-- ------------------------------------------------------------ reading RAM

local function r(a) return State.read8(a) end

function M.party()
    local out = {}
    for i = 0, math.min(r(A.partyCount), 6) - 1 do
        local base = A.party + i * A.partyLen
        out[#out + 1] = {species = r(base), status = r(base + 32), hp = r(base + 34) * 256 + r(base + 35),
            maxhp = r(base + 36) * 256 + r(base + 37), egg = r(A.partySpecies + i) == EGG}
    end
    return out
end

-- The Items pocket: list {id, ...} in order, and {[id] = count}.
function M.items()
    local list, bag = {}, {}
    local n = r(A.numItems)
    if n > 20 then n = 0 end
    for i = 0, n - 1 do
        local id, qty = r(A.numItems + 1 + i * 2), r(A.numItems + 2 + i * 2)
        list[#list + 1] = id
        bag[id] = (bag[id] or 0) + qty
    end
    return list, bag
end

-- Whether anything in the bag gives HP back.
function M.has_heals()
    local _, bag = M.items()
    return M.heal_choice(1, bag) ~= nil
end

-- ------------------------------------------------------------ driving it

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end

local function cursor_to(y)
    for _ = 1, 12 do
        local cy = r(A.menuY)
        if cy == y then return true end
        press(cy < y and "Down" or "Up")
        frames(4)
    end
    return r(A.menuY) == y
end

-- In a pocket's list: the cursor to entry i (0-based), scrolling as it goes.
local function list_to(i)
    for _ = 1, 40 do
        local at = r(A.scroll) + r(A.menuY) - 1
        if at == i then return true end
        press(at < i and "Down" or "Up")
        frames(4)
    end
    return false
end

local function take(name)
    local f = H[name]; H[name] = nil
    return f ~= nil
end

local function name_of(sp) return Names[sp] or ("#" .. tostring(sp)) end
M.name_of = name_of

-- The menus, for items used on party members one at a time - driven by
-- 1.2.0's tested code (data/potions.lua: Kill mode's "Use potions", run
-- for hours in the user bot): each menu told apart by the menu block the
-- game sets up as it opens, a press repeated only while the same menu is
-- still up, and B until everything's closed at the end. (The hook-driven
-- driver before it got stuck closing the Pack in the game, 2026-11-08.)
-- next_job() -> nil (nothing more to do) or {i = party index (1-based),
-- item, ok = function(mon now) -> it worked, done = text, failed = text,
-- give_up = function(), worked = optional fn() -> the item went through
-- (cures: the status gone; default: the HP went up)}. Call it standing in
-- the overworld (no battle, no script). Returns how many items worked.
local Potions = require("data.potions")
local function ctx_for(worked)
    local hideList = false
    local function read(a)
        if hideList and a == A.menuItems then
            if not H.startMenu then return 0 end
            hideList = false
        end
        return r(a)
    end
    return {
        read8 = read, read16 = function(a) return read(a) * 256 + read(a + 1) end,
        press = function(b) press(b) end,
        -- (false once a battle has started - nothing more to press then)
        wait = function(n)
            for _ = 1, n do emu.frameadvance(); if State.in_battle() then return false end end
            return true
        end,
        back_out = function()
            for _ = 1, 8 do
                press("B")
                for _ = 1, 20 do emu.frameadvance() end
            end
        end,
        -- (never written: only the Start menu's count is ever "cleared", and
        -- that's the read-side hide above)
        write8 = function(a, v)
            if a == A.menuItems and v == 0 and M._mem then hideList = true; H.startMenu = nil end
        end,
        idle = State.moving and function() return not State.moving() end or nil,
        log = function() end,
        menuItemsAddr = A.menuItems, cursorYAddr = A.menuY, curItemAddr = A.curItem,
        itemsAddr = A.numItems + 1, partyCountAddr = A.partyCount,
        -- (the Items pocket told by wCurPocket too, not by wCurItem alone -
        -- a TM's number reads as an item; the audit, 2026-11-15)
        curPocketAddr = A.curPocket,
        worked = worked,
    }
end

-- Give itemId (from the Items pocket) to party slot i (1-based) to hold -
-- the same menus as using one, GIVE instead of USE (data/held.lua decides
-- what). true, or false and why.
M.HELD_OFFSET = 1          -- (the party struct's held item)
function M.give(itemId, i)
    local heldAddr = A.party + (i - 1) * A.partyLen + M.HELD_OFFSET
    local ctx = ctx_for(function() return r(heldAddr) == itemId end)
    ctx.give = true
    ctx.yes_no = function() return Screen.yes_no_waiting() end
    ctx.answer_yes = function() Screen.answer(true, press) end
    ctx.text_waiting = function() return ButtonWait and ButtonWait.waiting() end
    local ok, why = Potions.use(ctx, itemId, i - 1)
    -- (the RAM decides: a give that back_out's B finished went through)
    local held = r(heldAddr) == itemId
    return held, (not held) and why or nil
end

-- Teach TM number tmNum to party slot i (1-based), forgetting the move in
-- forgetSlot (1-4; nil when it has a free slot) - data/tms.lua decides
-- what. The way a player does it: START, PACK, the TM/HM pocket, the TM,
-- USE, YES to "Teach X to a POKEMON?", the Pokemon, YES to "Delete an older
-- move?", the move to forget. Each step told apart by the game itself: the
-- pocket menus' own routines (the hooks), wCurItem (the TM under the
-- cursor, by number), the party screen's routine, the question on the
-- screen. Anything else is answered NO, and it backs out with B (out of
-- battle B only closes menus). true, or false and why.
local TMS_HMS = 0xD859
function M.teach_tm(tmNum, i, forgetSlot, moveId)
    local base = A.party + (i - 1) * A.partyLen
    local function knows() for k = 0, 3 do if r(base + 2 + k) == moveId then return true end end return false end
    local before = r(TMS_HMS + tmNum - 1)
    if before == 0 then return false, "that TM isn't in the bag" end
    -- (an HM - 51-57 - isn't used up: taught once it knows the move; a TM
    -- once it knows it and the bag has one fewer)
    local function done() return knows() and (tmNum > 50 or r(TMS_HMS + tmNum - 1) < before) end
    -- (out of every menu - and out of the learn-move questions: B is NO
    -- there, which never leaves them; YES to "Stop learning?" does)
    local function back_out()
        for _ = 1, 10 do
            local hStop, hForget = H.stopLearning or -1, H.forget or -1
            if Screen.yes_no_waiting() and hStop > hForget then
                Screen.answer(true, press)
                H.stopLearning, H.forget = nil, nil
            elseif Screen.yes_no_waiting() and hForget > hStop then
                Screen.answer(false, press)      -- (NO to "Delete an older move?": "Stop learning?" comes next)
            else
                press("B")
            end
            frames(20)
        end
    end
    local function fail(why) back_out(); return false, why end
    local function recent(name, n) local f = H[name]; return f and emu.framecount() - f <= (n or 30) end
    -- standing still first (a step into grass mid-menu starts a battle):
    -- settled - a battle or a call that came instead handed back, nothing
    -- pressed (State.settle; the Route 35 replay, 2026-11-16)
    if State.settle then
        local came = State.settle(8, 240)
        if came == "battle" then return false, "a battle started" end
        if came == "script" then return false, "a script started (a phone call?)" end
    else
        for _ = 1, 120 do
            frames(1)
            if not State.moving or not State.moving() then break end
        end
    end
    -- START, PACK
    for k in pairs(H) do H[k] = nil end
    -- (Start again until the START menu opens: one pressed just after a
    -- step or while the last menu is still closing is ignored - pc.lua's
    -- and item_farm's lesson. Again only while its hook hasn't run: a
    -- second Start into an open menu would close it. The audit, 2026-11-15:
    -- one lost Start ended the whole teaching round)
    local packRow = nil
    for _ = 1, 5 do
        if State.in_battle() then return false, "a battle started" end
        press("Start")
        for _ = 1, 30 do
            frames(4)
            if State.in_battle() then return false, "a battle started" end
            local count = H.startMenu and r(A.menuItems) or 0
            if count >= 1 and count <= 10 then
                for k = 1, count do if r(A.menuItems + k) == STARTMENU_PACK then packRow = k end end
                if packRow then break end
            end
        end
        if packRow or H.startMenu then break end
        frames(10)
    end
    if not packRow then return fail("the Start menu didn't open") end
    frames(10)
    -- (PACK: the cursor checked on its row before every A, and A again only
    -- while the START menu is still waiting with it there and no pocket has
    -- opened - never an A on SAVE or POKéMON; the audit, 2026-11-15)
    local function pocket_up() return recent("pocket0") or recent("pocket1") or recent("pocket2") or recent("pocket3") end
    local open = false
    for _ = 1, 4 do
        if r(A.menuY) ~= packRow then cursor_to(packRow) end
        if r(A.menuY) ~= packRow then break end
        press("A")
        for _ = 1, 60 do
            frames(1)
            if pocket_up() then open = true; break end
        end
        if open or not (Screen.menu_waiting() and r(A.menuY) == packRow) then break end
    end
    if not open then
        for _ = 1, 45 do
            frames(4)
            if pocket_up() then open = true; break end
        end
    end
    if not open then return fail("the Pack didn't open") end
    -- the TM/HM pocket: Left from Items, or round
    for _ = 1, 5 do
        if r(A.curPocket) == 3 and recent("pocket3", 60) then break end
        press("Left")
        frames(30)
    end
    if r(A.curPocket) ~= 3 then return fail("couldn't get to the TM/HM pocket") end
    -- the TM: wCurItem is the TM number under the cursor here
    local on = false
    for _ = 1, 70 do
        local cur = r(A.curItem)
        if cur == tmNum then on = true; break end
        press((cur == 0 or cur > 57 or cur > tmNum) and "Up" or "Down")
        frames(8)
    end
    if not on then return fail("couldn't find the TM in its pocket") end
    frames(10)
    -- (A again until the box opens: the list misses a short tap right after
    -- the cursor moved - mart.lua's BUY list, Azalea. Again only while the
    -- TM is still under the cursor in its pocket and no box has started;
    -- the audit, 2026-11-15)
    H.submenu = nil
    for _ = 1, 3 do
        press("A")
        local boxed = false
        for _ = 1, 40 do
            frames(1)
            local c = Screen.cursor()
            local w = c and c.word:upper() or ""
            if H.submenu or w == "USE" or w == "GIVE" or w == "QUIT" then boxed = true; break end
        end
        if boxed or r(A.curItem) ~= tmNum or r(A.curPocket) ~= 3 then break end
    end
    -- USE / GIVE / QUIT
    local onUse = false
    for _ = 1, 40 do
        frames(4)
        local c = Screen.cursor()
        if c and c.word:upper() == "USE" then onUse = true; break end
        if c and (c.word:upper() == "GIVE" or c.word:upper() == "QUIT") then press("Up"); frames(6) end
    end
    if not onUse then return fail("the USE box didn't open") end
    frames(8)
    local left = false
    for _ = 1, 5 do
        press("A")
        for _ = 1, 45 do
            frames(1)
            local c = Screen.cursor()
            if not (c and c.word:upper() == "USE") then left = true; break end
        end
        if left then break end
    end
    if not left then return fail("A on USE did nothing") end
    -- the questions, the party screen, the move to forget
    local n, asked, picked, forgot = 0, false, false, false
    for k in pairs(H) do H[k] = nil end
    while n < 60 * 40 do
        if done() then break end
        local text = (Screen.text() or ""):lower()
        -- (not "can't learn" alone: a full moveset's "But X can't learn more
        -- than four moves." has it too, half printed even without "more" -
        -- the game's _AskForgetMoveText; the TM's own refusal is "X is not
        -- compatible with Y." then "It can't learn Y.", section 3 review,
        -- 2026-11-15)
        if text:find("not compatible") or text:find("it can't learn") then return fail("it can't learn that TM") end
        if Screen.yes_no_waiting() then
            Screen.wait_yes_no(300)
            text = (Screen.text() or ""):lower()
            -- (which question, by the game's routine that asked it last:
            -- "Stop learning?" - LearnMove.cancel; "Delete an older move?" -
            -- ForgetMove; else the TM's own "Teach X to a POKEMON?")
            local fStop, fForget = H.stopLearning or -1, H.forget or -1
            local yes
            if fStop > fForget then
                -- (no room meant: YES ends it cleanly; room meant: NO goes
                -- back to the forget question, which then gets YES)
                yes = forgetSlot == nil
                if yes then
                    Screen.answer(true, press)
                    frames(30)
                    return fail("the game asked to forget a move - there should have been room")
                end
            elseif fForget >= 0 then
                yes = forgetSlot ~= nil
            else
                yes = text:find("teach") ~= nil
                if yes then asked = true end
            end
            Screen.answer(yes, press)
            n = n + 30
        elseif recent("forgetList", 120) or text:find("forgotten") then
            if not forgetSlot then return fail("asked what to forget - there should be room") end
            -- (the list itself first, taking input - the cursor on a move - as
            -- in fighter.lua: an A while "Which move should be forgotten?"
            -- still prints is lost, and slot 1 looked "chosen" at once)
            for _ = 1, 300 do
                local c = Screen.cursor()
                local w = c and c.word:upper() or ""
                if w ~= "" and w ~= "YES" and w ~= "NO" and (Screen.text() or ""):lower():find("forgotten") then break end
                emu.frameadvance()
            end
            frames(4)
            H.forgetList = nil
            local gone = false
            for _ = 1, 4 do
                frames(10)
                -- (the cursor on that move before every A - an A anywhere
                -- else forgets the wrong move for good; not there after two
                -- walks: out, never a guess. The audit, 2026-11-15)
                if not cursor_to(forgetSlot) then cursor_to(forgetSlot) end
                if r(A.menuY) ~= forgetSlot then return fail("couldn't put the cursor on the move to forget") end
                press("A")
                for _ = 1, 60 do
                    if not (Screen.text() or ""):lower():find("forgotten") then gone = true; break end
                    emu.frameadvance()
                end
                if gone then break end
            end
            forgot = gone
            n = n + 60
        elseif recent("partyMenu", 20) and not picked then
            -- (the party list's deaf first frames: its menu loop running
            -- first, the cursor checked on slot i, and A again only while
            -- the list is still waiting with the cursor there - item_farm's
            -- party step. It used to be one A, then nothing pressed for 40
            -- seconds when it was lost; the audit, 2026-11-15)
            frames(20)
            for _ = 1, 60 do
                if Screen.menu_waiting() then break end
                emu.frameadvance()
            end
            for _ = 1, 4 do
                if r(A.menuY) ~= i then cursor_to(i) end
                if r(A.menuY) ~= i then return fail("couldn't put the party cursor on slot " .. i) end
                press("A")
                -- (moved on: the list stopped waiting for 10 frames, or a
                -- text / YES/NO came up, or it's learned)
                local quiet = 0
                for _ = 1, 60 do
                    emu.frameadvance()
                    if ButtonWait.waiting() or Screen.yes_no_waiting() or done() then picked = true; break end
                    quiet = Screen.menu_waiting() and 0 or quiet + 1
                    if quiet >= 10 then picked = true; break end
                end
                if picked then break end
            end
            if not picked then return fail("the party screen didn't take A") end
            n = n + 40
        elseif ButtonWait.waiting() then
            n = n + ButtonWait.advance(press, "A")
        else
            emu.frameadvance()
            n = n + 1
        end
        if State.in_battle() then return false, "a battle started" end
    end
    frames(30)
    back_out()
    if done() then return true end
    return false, (asked and picked) and "the move didn't go in" or "it never got to the party screen"
end

-- A vitamin or a PP UP (data/boost.lua decides what) on party slot i
-- (1-based); a PP UP on its move moveSlot (1-4), picked on the game's
-- "Raise PP of which move?" list. worked() -> the RAM shows it went in
-- (the stat exp or the PP Up bits up). true, or false and why.
function M.use_boost(itemId, i, moveSlot, worked)
    local ctx = ctx_for(worked)
    ctx.text_waiting = function() return ButtonWait and ButtonWait.waiting() end
    if moveSlot then
        local pickedAt = nil
        ctx.pick_move = function()
            local text = (Screen.text() or ""):lower()
            if not text:find("which move") or not Screen.menu_waiting() then return false end
            if pickedAt and emu.framecount() - pickedAt < 60 then return true end
            frames(10)
            if not cursor_to(moveSlot) then cursor_to(moveSlot) end
            if r(A.menuY) ~= moveSlot then return false end
            press("A")
            pickedAt = emu.framecount()
            return true
        end
    end
    local ok, why = Potions.use(ctx, itemId, i - 1)
    if not ok and worked() then return true end
    return ok, why
end

local function use_items(next_job, say, cap)
    local worked, tries, uses = 0, {}, 0
    while uses < (cap or 12) do
        local job = next_job()
        if not job then break end
        uses = uses + 1
        tries[job.i] = (tries[job.i] or 0) + 1
        local okUse, why = Potions.use(ctx_for(job.worked), job.item, job.i - 1)
        local m = M.party()[job.i]
        if okUse and m and job.ok(m) then
            worked = worked + 1
            tries[job.i] = 0
            say(job.done)
        else
            if not okUse then say(string.format("(Couldn't use %s: %s.)", M.item_name(job.item), tostring(why))) end
            if tries[job.i] >= 2 then say(job.failed); job.give_up() end
            if why == "a battle started" then break end
        end
    end
    -- (every menu shut before handing back: the Pack left open after the
    -- last potion reads as a running script (wScriptMode 1, wScriptRunning
    -- FF), and the walker waited it out for good - the Gold run's League
    -- stalls, 2026-12-13, a screenshot showed the Items pocket still up.
    -- B on the overworld does nothing; bounded)
    if uses > 0 and not State.in_battle() then
        -- (2 s of no script before it counts as shut, not half a second:
        -- the Pack came back after a Full Restore's text once this had
        -- already stopped looking, and stayed up - the Gold run, 2026-12-17,
        -- story.run_script's watchdog found the Items pocket open)
        local clear = 0
        for _ = 1, 24 do
            if State.in_battle() then break end
            if State.script_running() then
                clear = 0
                press("B")
                for _ = 1, 20 do emu.frameadvance() end
            else
                clear = clear + 1
                if clear >= 6 then break end
                for _ = 1, 20 do emu.frameadvance() end
            end
        end
    end
    return worked
end

local function said_no_cure(m, say)
    local key = m.species .. ":" .. m.status
    if not M.warned[key] then
        M.warned[key] = true
        say(string.format("%s is %s and there's nothing in the bag to cure it.", name_of(m.species), M.status_name(m.status)))
    end
end

-- Cure everyone who has a status and an item for it. opts.say(text) for
-- the log. Returns how many were cured (0 without opening a menu when
-- nobody needs it or there's nothing to cure them with).
-- opts.only = {[index] = true}: just those.
function M.cure_party(opts)
    opts = opts or {}
    local say = opts.say or log
    local skip = {}
    if opts.only then
        for i = 1, 6 do if not opts.only[i] then skip[i] = true end end
    end
    return use_items(function()
        local party = M.party()
        local _, bag = M.items()
        while true do
            local i, st = M.wanted(party, skip)
            if not i then return nil end
            local m = party[i]
            local item = M.choose(st, bag)
            if item then
                local statusAddr = A.party + (i - 1) * A.partyLen + 32
                return {i = i, item = item,
                    worked = function() return r(statusAddr) & st == 0 end,
                    ok = function(now)
                        if now.status & st ~= 0 then return false end
                        M.warned[m.species .. ":" .. st] = nil
                        return true
                    end,
                    done = string.format("Used %s on %s - no longer %s.", M.item_name(item), name_of(m.species), M.status_name(st)),
                    failed = string.format("Couldn't cure %s with %s - leaving it.", name_of(m.species), M.item_name(item)),
                    give_up = function() skip[i] = true end}
            end
            said_no_cure(m, say)
            skip[i] = true
        end
    end, say)
end

-- Potions on the lead until it has at least `share` of its HP (0.3): the
-- smallest that fills it up each time, else the biggest. Returns how many
-- were used, and whether the lead is up there now.
-- opts.slot: that party slot instead of the lead.
function M.heal_lead(share, opts)
    opts = opts or {}
    local say = opts.say or log
    local gaveUp = false
    local function who(party)
        if opts.slot then
            local m = party[opts.slot]
            if m and not m.egg and m.hp > 0 then return opts.slot end
            return nil
        end
        return M.lead(party)
    end
    local used = use_items(function()
        if gaveUp then return nil end
        local party = M.party()
        local i = who(party)
        if not i then return nil end
        local m = party[i]
        if m.hp >= share * m.maxhp then return nil end
        local _, bag = M.items()
        local item = M.heal_choice(m.maxhp - m.hp, bag)
        if not item then return nil end
        local hp0 = m.hp
        return {i = i, item = item,
            ok = function(now) return now.hp > hp0 end,
            done = string.format("Used %s on %s (HP was %d/%d).", M.item_name(item), name_of(m.species), hp0, m.maxhp),
            failed = string.format("%s gave %s no HP - stopping.", M.item_name(item), name_of(m.species)),
            give_up = function() gaveUp = true end}
    end, say)
    local party = M.party()
    local i = who(party)
    return used, i ~= nil and party[i].hp >= share * party[i].maxhp
end

-- An item's id by its name ("REVIVE"), or nil.
local function item_id(name)
    for id, n in pairs(D.items or {}) do if n == name then return id end end
    return nil
end

-- The whole party back up from the Pack - the Elite Four's rooms have no
-- Center between them (docs/section9_draft.md piece C): a MAX REVIVE (else
-- a REVIVE) for each fainted one, potions till each has opts.share (0.9)
-- of its HP, then the cures (cure_party). opts.say(text). Returns how many
-- items worked.
function M.heal_party(opts)
    opts = opts or {}
    local say = opts.say or log
    local share = opts.share or 0.9
    local revives = {item_id("MAX_REVIVE"), item_id("REVIVE")}
    local skip = {}
    local used = use_items(function()
        local party = M.party()
        local _, bag = M.items()
        for i, m in ipairs(party) do
            if not m.egg and not skip[i] then
                local item, what
                if m.hp == 0 then
                    for _, id in ipairs(revives) do if id and (bag[id] or 0) > 0 then item = id; break end end
                    what = "revived"
                elseif m.hp < share * m.maxhp then
                    item = M.heal_choice(m.maxhp - m.hp, bag)
                    what = "healed"
                end
                if item then
                    local hp0 = m.hp
                    return {i = i, item = item,
                        ok = function(now) return now.hp > hp0 end,
                        done = string.format("Used %s on %s - %s (HP was %d/%d).", M.item_name(item), name_of(m.species), what, hp0, m.maxhp),
                        failed = string.format("%s did nothing for %s - leaving it.", M.item_name(item), name_of(m.species)),
                        give_up = function() skip[i] = true end}
                elseif m.hp < share * m.maxhp then
                    skip[i] = true
                end
            end
        end
        return nil
    end, say, 30)
    return used + (M.cure_party({say = say}) or 0)
end

-- Its ROM hooks only while it's in use (the "Bag" hook group - data/memory.lua;
-- the speed check, 2026-11-11: always-on hooks slowed BizHawk's core ~10x).
-- Wrapped here, before anything keeps its own copy of these.
-- (give too: its Start menu is told open by the startMenu hook - ctx_for)
for _, name in ipairs({"cure_party", "heal_lead", "teach_tm", "give", "heal_party", "use_boost"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("Bag", f, ...) end
        return f(...)
    end
end

return M
