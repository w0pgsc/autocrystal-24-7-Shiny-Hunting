-- field_hunt.lua (lives in modules/data/)
-- Fishing and Headbutt for the hunt, the way a player does them: buttons
-- only - no RAM writes, no savestates (the stream's rules). Three things:
--   * the rods: which ones are in the Key Items pocket, which one is on
--     SELECT, and registering one (START, PACK, Key Items, the rod, SEL);
--   * one cast (fish_cast) and one Headbutt (headbutt_try), copied from the
--     user bot's tested cycles (modules/fishing.lua do_fish_cycle,
--     modules/headbutt.lua do_headbutt_cycle): 1-64 random frames first,
--     then the button - and here each one ends when the game says how it
--     went, not after a fixed number of presses;
--   * whether a battle starting where you stand gets its DVs pinned by the
--     "speckle" intro (pinned) - see data/tree_overlay.lua.
-- Neither handles the battle: after "encounter" the caller runs
-- Walker.interruptions(opts), which fights, catches or runs.
--
-- Each step is told apart by the game itself: its own routines (ROM hooks
-- in the "Field" group - on only while one of these runs, the speed rule:
-- data/memory.lua), the RAM it keeps (wRegisteredItem, wKeyItems,
-- wTempWildMonSpecies, wBattleMode, the script flags), and the screen.
-- Addresses from pokecrystal11.sym; Crystal 1.0 (pokecrystal (1).sym) has
-- every one of them at the same place.

local M = {}

local Screen = require("data.screen")
local State, ButtonWait, Bag, World
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
local HOOKS = {
    -- the menus (the same routines data/bag.lua watches)
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput: the START menu takes input
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2: it's closed again
    pocket0 = rom(0x04, 0x4067),      -- Pack.ItemsPocketMenu
    pocket1 = rom(0x04, 0x4198),      -- Pack.BallsPocketMenu
    pocket2 = rom(0x04, 0x40A6),      -- Pack.KeyItemsPocketMenu
    pocket3 = rom(0x04, 0x40E8),      -- Pack.TMHMPocketMenu
    submenu = rom(0x04, 0x4235),      -- Pack.build_menu: the rod's USE / SEL / QUIT
    registered = rom(0x04, 0x43C2),   -- RegisterItem: SEL went through
    -- the cast (FishFunction's jumptable, engine/events/overworld.asm)
    failFish = rom(0x03, 0x4FF1),     -- .FailFish: surfing, or not facing water - no script
    gotBite = rom(0x03, 0x4FF4),      -- .FishGotSomething: "Oh! A bite!"
    noBite = rom(0x03, 0x5002),       -- .FishNoBite: "Not even a nibble!"
    noFish = rom(0x03, 0x5010),       -- .FishNoFish: the map has no fish at all
    -- the tree
    headbuttNo = rom(0x03, 0x4EDA),   -- TryHeadbuttOW.no: nobody in the party knows HEADBUTT
    yesNo = rom(0x00, 0x1DD2),        -- PlaceYesNoBox: "Want to HEADBUTT it?"
}
local A = {
    menuY = 0xCFA9,           -- wMenuCursorY (Start menu, Pack list and its box all use it)
    menuItems = 0xD03E,       -- wMenuItemsList: the START menu's entries (count, then ids)
    curItem = 0xD106,         -- wCurItem: the item highlighted / picked in a pocket
    curPocket = 0xCF65,       -- wCurPocket: 0 Items, 1 Balls, 2 Key Items, 3 TM/HM
    numKeyItems = 0xD8BC,     -- wNumKeyItems, then wKeyItems: one id each, $FF after
    keyItems = 0xD8BD,
    registered = 0xD95C,      -- wRegisteredItem: the item on SELECT (0 = none)
    tempWild = 0xD22E,        -- wTempWildMonSpecies: set the instant a cast bites
    fishingResult = 0xD1EF,   -- wFishingResult: 1 bite, 2 no bite, 0 no fish here (never cleared)
    environment = 0xD19A,     -- wEnvironment
    mapTile = 0xC639,         -- wBattleMonLevel outside battle: a tile of the map buffer
    enemyLevel = 0xD213,      -- wEnemyMonLevel: the LAST enemy's level until a battle sets it
    direction = 0xD4DE,       -- wPlayerDirection: 0 down, 4 up, 8 left, 12 right
    tileDown = 0xC2FA,        -- wTileDown, Up, Left, Right: collision of the four neighbours
    partyCount = 0xDCD7, partySpecies = 0xDCD8, party = 0xDCDF, partyLen = 0x30,
}
-- The 2D menu block right before wMenuCursorY (data/potions.lua: how 1.2.0
-- tells its menus apart): w2DMenuCursorInitX, w2DMenuNumRows, wMenuJoypadFilter.
local INIT_X, NUM_ROWS, JOYPAD_FILTER = -7, -6, -1
local SCROLL_BUTTONS = 0xC0   -- D_UP | D_DOWN: only a scrolling menu (the Pack list) exits on them
local STARTMENU_PACK = 2
local KEY_POCKET = 2
local SEL_ROW = 2             -- MenuHeader_UnusableKeyItem (pack.asm): USE / SEL / QUIT - a rod's box
M.RODS = {old = 0x3A, good = 0x3B, super = 0x3D}
local ROD_NAME = {[0x3A] = "OLD ROD", [0x3B] = "GOOD ROD", [0x3D] = "SUPER ROD"}
local HEADBUTT = 0x1D         -- the move
local EGG = 0xFD
-- The battle intro's "cave" kinds (StartTrainerBattle_DetermineWhichAnimation:
-- CAVE, ENVIRONMENT_5, DUNGEON) - no speckle there, nothing pinned.
local CAVE_ENVIRONMENTS = {[4] = true, [5] = true, [7] = true}
local HEADBUTT_TREE = {[0x15] = true, [0x1D] = true}   -- CheckHeadbuttTreeTile
local WATER = 1               -- CollisionPermissionTable's low nibble (world.lua's PERM)

-- Before every cast and every Headbutt, 1-M.JITTER idle frames. 0 turns it off.
M.JITTER = 64

local H = {}       -- hook name -> the frame it last ran on

-- setup(state, buttonWait, mem, bag, logger, world): bag and world are
-- optional - bag for item names in the log, world (data/world.lua) for its
-- collision table, so a cast that can't work isn't even tried.
function M.setup(state, buttonWait, mem, bag, logger, world)
    State, ButtonWait, Bag, World = state, buttonWait, bag, world
    M._mem = mem
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "Field " .. name, nil, "Field")
        end
    end
end

local function r(a) return State.read8(a) end
local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
-- (a hook time ahead of now - a savestate was loaded since - doesn't count)
local function fired(name)
    local f = H[name]
    return f ~= nil and emu.framecount() - f >= 0
end
local function clear_hooks() for k in pairs(H) do H[k] = nil end end
local function jitter()
    if M.JITTER and M.JITTER > 0 then pcall(require("data.rng_enabler").enable_randomness, M.JITTER) end
end
local function real_script()
    if State.real_script then return State.real_script() end
    return State.script_running()
end
local function rod_name(id)
    if Bag and Bag.item_name then
        local ok, n = pcall(Bag.item_name, id)
        if ok and n then return n end
    end
    return ROD_NAME[id] or ("item #" .. tostring(id))
end

-- ------------------------------------------------------------ the rods

-- The Key Items pocket: {id, ...} in pocket order.
function M.key_items()
    local out = {}
    local n = r(A.numKeyItems)
    if n > 25 then n = 0 end          -- (MAX_KEY_ITEMS)
    for i = 0, n - 1 do
        local id = r(A.keyItems + i)
        if id == 0xFF then break end
        out[#out + 1] = id
    end
    return out
end

local function key_index(id)
    for i, k in ipairs(M.key_items()) do if k == id then return i end end
    return nil
end

function M.rods_owned()
    local own = {}
    for _, id in ipairs(M.key_items()) do own[id] = true end
    return {old = own[M.RODS.old] == true, good = own[M.RODS.good] == true, super = own[M.RODS.super] == true}
end

-- The rod on SELECT: its item id, or nil. Only while it's still in the
-- pocket - the game's own test (CheckRegisteredItem.CheckKeyItem: IsInArray
-- on wKeyItems), so a key item added or taken later doesn't unregister it.
function M.rod_registered()
    local id = r(A.registered)
    if ROD_NAME[id] and key_index(id) then return id end
    return nil
end

-- ------------------------------------------------------------ the speckle

-- Whether a battle starting here gets the speckle intro, which calls Random
-- ~7,500 times and pins the DVs (at the Azalea Heracross tree shiny
-- Heracross got ~50x rarer - diagnose_headbutt_rng.lua, the README). The
-- game compares "your level" + 3 - really C639, a tile of the map buffer
-- outside battle - with wEnemyMonLevel, the LAST enemy's level (this
-- battle's isn't set yet): carry = speckle. `level`: the wild ones' level
-- here - after the first battle at this spot it's theirs that counts - so
-- the larger of the two. Caves (CAVE, ENVIRONMENT_5, DUNGEON) never get it.
-- Read it standing in the overworld: in a battle C639 is your Pokemon's
-- level, and a menu scribbles over it until it closes (closing redraws it -
-- ExitAllMenus -> LoadOverworldTilemap -> LoadMetatiles). Also returns the tile.
function M.pinned(level)
    if CAVE_ENVIRONMENTS[r(A.environment)] then return false end
    if State.in_battle and State.in_battle() then return false end
    local tile = r(A.mapTile)
    local threshold = (tile + 3) % 256          -- (the game's add 3 wraps)
    -- (third value: pinned by this spot's own level - for good; false: only
    -- by the last battle's higher level, which one battle here resets -
    -- review, 2026-11-14)
    return threshold < math.max(level or 0, r(A.enemyLevel)), tile, threshold < (level or 0)
end

-- ------------------------------------------------------------ registering

-- Up/Down until wMenuCursorY is row; true once it's there (potions.lua's to_row).
local function to_row(row)
    for _ = 1, 10 do
        local cy = r(A.menuY)
        if cy == row then return true end
        press(cy < row and "Down" or "Up")
        frames(10)
    end
    return r(A.menuY) == row
end

local function menu_x() return r(A.menuY + INIT_X) end
local function menu_rows() return r(A.menuY + NUM_ROWS) end
local function menu_buttons() return r(A.menuY + JOYPAD_FILTER) end
local function menu_state()
    return string.format("menu column %d, rows %d, buttons %d", menu_x(), menu_rows(), menu_buttons())
end

-- Back out of every menu with B (out of battle B only closes menus, and a
-- spare one in the overworld does nothing - not even facing water): the
-- "Registered the X." text, the Pack, the START menu.
local function back_out()
    H.menuClosed = nil
    for _ = 1, 8 do
        if fired("menuClosed") and not Screen.menu_waiting() and not ButtonWait.waiting() then break end
        press("B")
        frames(20)
    end
    frames(10)
end

-- Put rodId (M.RODS.*) on SELECT the way a player does it: START, PACK,
-- the Key Items pocket, the rod, A, SEL - then B out to the overworld.
-- Driven like 1.2.0's tested potions code (data/potions.lua): each menu
-- told apart by the menu block the game sets up as it opens, and the game's
-- own routines (hooks) - a press repeated only while the same menu is still
-- up. The START menu's list isn't cleared first (that would be a RAM write):
-- StartMenu.GetInput running says it's open. Call it standing in the
-- overworld (no battle, no script). true, or false and why; already on
-- SELECT: true without a press. opts.say(text) for the log.
-- NOT RUN IN THE GAME YET (2026-11-14) - the offline test's pretend Pack only.
function M.register_rod(rodId, opts)
    opts = opts or {}
    local say = opts.say or log
    if not ROD_NAME[rodId] then return false, "not a rod: " .. tostring(rodId) end
    if r(A.registered) == rodId and key_index(rodId) then return true end
    if not key_index(rodId) then return false, "no " .. rod_name(rodId) .. " in the Key Items pocket" end
    if State.in_battle() then return false, "in a battle" end
    local function fail(why)
        back_out()
        say(string.format("(Couldn't put the %s on SELECT: %s.)", rod_name(rodId), why))
        return false, why
    end
    -- standing still first (a step into grass mid-menu starts a battle)
    local still = 0
    for _ = 1, 180 do
        frames(1)
        if State.in_battle() then return false, "a battle started" end
        still = ((not State.moving or not State.moving()) and not real_script()) and still + 1 or 0
        if still >= 10 then break end
    end
    if still < 10 then return false, "the player never stood still" end

    -- press_until(button, done, still_here, what): potions.lua's - again
    -- only while the menu it was meant for is still up where it was.
    local function press_until(button, done, still_here, what)
        for _ = 1, 4 do
            press(button)
            for _ = 1, 8 do
                frames(5)
                if State.in_battle() then return false, "a battle started" end
                if done() then return true end
            end
            if not still_here() then
                for _ = 1, 12 do
                    frames(5)
                    if done() then return true end
                end
                return false, what .. " (" .. menu_state() .. ")"
            end
        end
        return false, what .. " after 4 presses (" .. menu_state() .. ")"
    end

    -- START: PACK's row from the list the game builds as it opens (no
    -- POKEDEX early on), read once StartMenu.GetInput has run.
    clear_hooks()
    press("Start")
    local packRow
    for _ = 1, 30 do
        frames(4)
        if State.in_battle() then return false, "a battle started" end
        if fired("startMenu") then
            local count = r(A.menuItems)
            if count >= 1 and count <= 10 then
                for k = 1, count do if r(A.menuItems + k) == STARTMENU_PACK then packRow = k end end
                local cy = r(A.menuY)
                if packRow and cy >= 1 and cy <= count and menu_buttons() & SCROLL_BUTTONS == 0 then break end
                packRow = nil
            end
        end
    end
    if not packRow then return fail("the Start menu didn't open") end
    frames(10)
    local startX = menu_x()
    if not to_row(packRow) then return fail("couldn't get to PACK") end

    -- PACK: open once a pocket's own menu routine has run.
    local function pack_open()
        return fired("pocket0") or fired("pocket1") or fired("pocket2") or fired("pocket3")
    end
    local ok, why = press_until("A", pack_open, function()
        return menu_x() == startX and r(A.menuY) == packRow
    end, "the Pack didn't open")
    if not ok then return fail(why) end
    frames(20)

    -- The Key Items pocket (the Pack remembers its last one): Items, Balls,
    -- Key Items, TM/HM go round with Right; the short way round.
    for _ = 1, 4 do
        local p = r(A.curPocket)
        if p == KEY_POCKET and fired("pocket2") then break end
        H.pocket0, H.pocket1, H.pocket2, H.pocket3 = nil, nil, nil, nil
        local steps = (KEY_POCKET - p) % 4
        press((steps == 1 or steps == 2) and "Right" or "Left")
        -- (until the next pocket's menu is up - Items to Key Items passes Balls)
        for _ = 1, 40 do frames(1); if pack_open() then break end end
        frames(10)
    end
    if r(A.curPocket) ~= KEY_POCKET or not fired("pocket2") then return fail("couldn't get to the Key Items pocket") end

    -- The rod: Up/Down checking wCurItem (the highlighted item) after every
    -- press, as potions.lua does in the Items pocket. Not in the list
    -- (CANCEL under it): Up.
    local on = false
    for _ = 1, 40 do
        local cur = r(A.curItem)
        if cur == rodId then on = true; break end
        local target, here = key_index(rodId), key_index(cur)
        if not target then break end
        press((here == nil or here > target) and "Up" or "Down")
        frames(8)
    end
    if not on then return fail("couldn't find it in the Key Items pocket") end
    frames(10)

    -- The rod -> its box: USE / SEL / QUIT (MenuHeader_UnusableKeyItem: 3
    -- rows, further right than the list, not a scrolling menu).
    local listX = menu_x()
    H.submenu = nil
    local function box_open()
        local x = menu_x()
        return fired("submenu") and menu_rows() == 3 and x ~= listX and x ~= 0 and menu_buttons() & SCROLL_BUTTONS == 0
    end
    ok, why = press_until("A", box_open, function()
        return menu_x() == listX and r(A.curItem) == rodId
    end, "the USE / SEL box didn't open")
    if not ok then return fail(why) end
    frames(10)
    if r(A.curItem) ~= rodId then return fail("the box is for another item") end
    if not to_row(SEL_ROW) then return fail(string.format("couldn't get to SEL (cursor on row %d)", r(A.menuY))) end
    -- (the screen agrees, when it can be read: the ▶ on SEL)
    local c = Screen.cursor()
    if c and c.word ~= "" and c.word:upper() ~= "SEL" then return fail("the cursor is on " .. c.word .. ", not SEL") end

    -- SEL: RegisterItem writes wRegisteredItem at once, then "Registered
    -- the X." waits for a button - back_out's B.
    local boxX = menu_x()
    H.registered = nil
    ok, why = press_until("A", function() return r(A.registered) == rodId end, function()
        return menu_x() == boxX and r(A.menuY) == SEL_ROW
    end, "SEL didn't take")
    if not ok then return fail(why) end
    frames(30)
    back_out()
    if State.in_battle() then return false, "a battle started" end
    if r(A.registered) ~= rodId then return false, "it isn't on SELECT after all" end
    say(string.format("Put the %s on SELECT.", rod_name(rodId)))
    return true
end

-- ------------------------------------------------------------ casting

-- The way the player faces: 0 down, 1 up, 2 left, 3 right (wTileDown's order).
local function facing_index() return (r(A.direction) & 0x0C) >> 2 end
local function faced_collision() return r(A.tileDown + facing_index()) end

-- Standing still and out of any script before a button: a phone call (it
-- can come any time we stand still) is waited out - opts.script() if
-- given, else its text moved on with B (B says NO to any question). false
-- once a battle is on.
local function settle(opts)
    for _ = 1, 600 do
        if State.in_battle() then return false end
        if real_script() then
            if opts.script then opts.script()
            else
                local n = 0
                while State.script_running() and not State.in_battle() and n < 3600 do
                    if ButtonWait.advance_text and ButtonWait.advance_text(Screen) then n = n + 1
                    else n = n + ButtonWait.advance(press, "B") end
                end
            end
            frames(4)
        elseif State.moving and State.moving() then
            frames(1)
        else
            return true
        end
    end
    return not State.in_battle()
end

-- One cast of the rod on SELECT, facing the water: the user bot's cycle -
-- 1-64 random frames, SELECT, then B (never A: once the text is gone an A
-- facing water asks "Want to SURF?" after the Fog Badge, and a second A
-- says YES) - until
--   "encounter"  a bite (wTempWildMonSpecies set) and its battle has begun
--                (the caller's Walker.interruptions takes it from there);
--                second value: the species;
--   "nothing"    "Not even a nibble!" and the fishing script is over
--                (second value "no fish here" when the map has none);
--   "no rod"     nothing on SELECT (register_rod first) - nothing pressed;
--   "surfing"    on the water - nothing pressed;
--   "not water"  the faced tile isn't water: the game's .FailFish (its
--                "This isn't the time to use that!" closed with B);
--   "nothing", "no cast"  SELECT never took (no script, no text, no
--                .FailFish after M.PRESS_TRIES presses) - not a fact about
--                the tile, so the hunt doesn't rule it out.
-- Call it standing on the shore facing the water (Walker.go to the spot
-- first). opts.script(): runs a script that's under way first (else B).
-- (the audit, 2026-11-15: SELECT was pressed once and trusted - a press the
-- game dropped came back as "not water" and banned a good shore tile for 6
-- hours; now nothing at all after it is pressed again, a few times at most)
M.PRESS_TRIES = 3
M.PRESS_WAIT = 60     -- idle frames after the button before it counts as dropped
function M.fish_cast(opts)
    opts = opts or {}
    if State.in_battle() then return "encounter", r(A.tempWild) end
    if not M.rod_registered() then return "no rod" end
    if State.surfing and State.surfing() then return "surfing" end
    if not settle(opts) then return "encounter", r(A.tempWild) end
    if World and World.PERM then
        local p = World.PERM[faced_collision()]
        if p ~= nil and p ~= WATER then return "not water" end
    end
    jitter()
    if State.in_battle() then return "encounter", r(A.tempWild) end

    clear_hooks()
    local facing, faced = facing_index(), faced_collision()
    press("Select")
    local n, idle, seen, bite, textSeen, tries = 0, 0, false, false, false, 1
    local CAP = 60 * 40
    while n < CAP do
        if State.in_battle() then return "encounter", r(A.tempWild) end
        if r(A.tempWild) ~= 0 or fired("gotBite") then bite = true end
        if State.script_running() then
            seen, idle = true, 0
            if ButtonWait.advance_text and ButtonWait.advance_text(Screen) then n = n + 1
            elseif ButtonWait.waiting() then n = n + ButtonWait.advance(press, "B")
            else emu.frameadvance(); n = n + 1 end
        elseif ButtonWait.advance_text and ButtonWait.advance_text(Screen) then
            n, idle, textSeen = n + 1, 0, true
        elseif ButtonWait.waiting() then
            -- (a text box outside a script: .FailFish's "This isn't the
            -- time to use that!", or "An item in the PACK may be registered")
            n = n + ButtonWait.advance(press, "B")
            idle, textSeen = 0, true
        else
            emu.frameadvance()
            n, idle = n + 1, idle + 1
            if seen and idle > 30 and not bite then
                if fired("noFish") or (not fired("noBite") and r(A.fishingResult) == 0) then return "nothing", "no fish here" end
                return "nothing"
            end
            -- (the game took SELECT: a hook of the cast's, a script or a text)
            local took = seen or bite or textSeen or fired("failFish") or fired("noBite") or fired("noFish")
            if not took and idle > M.PRESS_WAIT then
                -- (nothing at all: the SELECT was dropped - again, only while
                -- still standing there facing the same tile; the audit, 2026-11-15)
                if tries >= M.PRESS_TRIES or facing_index() ~= facing or faced_collision() ~= faced
                    or (State.moving and State.moving()) then
                    log(string.format("(Fishing: SELECT didn't take - %d presses, nothing happened.)", tries))
                    return "nothing", "no cast"
                end
                tries, idle = tries + 1, 0
                press("Select")
                n = n + 5
            end
            if not seen and not bite and (fired("failFish") or textSeen) and idle > 20 then
                -- ("This isn't the time to use that!" may still be printing:
                -- B through it before walking off - review, 2026-11-14)
                for _ = 1, 40 do
                    if not (ButtonWait.advance_text and ButtonWait.advance_text(Screen)) then
                        if ButtonWait.waiting() then ButtonWait.advance(press, "B") else frames(3) end
                    end
                end
                return "not water"
            end
            -- (a cast hook but no script after it: not a fact about the tile either)
            if took and not seen and not bite and idle > 180 then return "nothing", "no script" end
            if seen and bite and idle > 120 then break end
        end
    end
    if bite then
        log("(Fishing: a bite, but its battle never started.)")
        return "nothing", "the battle never started"
    end
    log("(Fishing: the cast never finished - " .. n .. " frames.)")
    return "nothing", "stuck"
end

-- ------------------------------------------------------------ the tree

local function party_knows(move)
    local n = r(A.partyCount)
    if n > 6 then return false end
    for i = 0, n - 1 do
        if r(A.partySpecies + i) ~= EGG then       -- (CheckPartyMove skips eggs)
            local base = A.party + i * A.partyLen
            for k = 2, 5 do if r(base + k) == move then return true end end
        end
    end
    return false
end
M.party_knows_headbutt = function() return party_knows(HEADBUTT) end

-- One Headbutt at the faced tree: the user bot's cycle - 1-64 random
-- frames, A at the tree - then the game's question answered YES (A on YES:
-- never B, which is NO), the text moved on with A, until
--   "encounter"    the battle has begun (the caller's Walker.interruptions);
--   "nothing"      "Nope. Nothing..." and the script is over;
--   "no headbutt"  nobody in the party knows HEADBUTT (nothing pressed), or
--                  the game said so (TryHeadbuttOW.no);
--   "nothing", "no script"  the A never took (no script after
--                  M.PRESS_TRIES presses) - not a fact about the party;
--   "not a tree"   the faced tile isn't a headbutt tree - nothing pressed
--                  (an A there could talk to someone or read a sign), or
--                  no longer faced when an A that didn't take is pressed again.
-- Call it standing at the tree, facing it (Walker.go to the spot first).
-- opts.script(): runs a script that's under way first (else B).
-- (the audit, 2026-11-15: the A was pressed once and trusted - one the game
-- dropped came back as "no headbutt", logged "Nobody in the party knows
-- Headbutt" and took the whole spot out for an hour; now nothing at all
-- after it is pressed again, a few times at most)
function M.headbutt_try(opts)
    opts = opts or {}
    if State.in_battle() then return "encounter" end
    if not party_knows(HEADBUTT) then return "no headbutt" end
    if not settle(opts) then return "encounter" end
    if not HEADBUTT_TREE[faced_collision()] then return "not a tree" end
    jitter()
    if State.in_battle() then return "encounter" end

    clear_hooks()
    local facing = facing_index()
    press("A")
    local n, idle, seen, answered, asked, tries = 0, 0, false, false, false, 1
    local CAP = 60 * 40
    while n < CAP do
        if State.in_battle() then return "encounter" end
        if fired("headbuttNo") and not seen then return "no headbutt" end
        if (fired("yesNo") or Screen.yes_no_waiting()) and not answered then
            -- "Want to HEADBUTT / it?" - once the box takes input
            H.yesNo = nil
            asked = true
            Screen.wait_yes_no(300)
            -- (a screen that can't be read - no charmap - says nothing: the
            -- only question at a tree is this one)
            local okText, t = pcall(Screen.text)
            local text = (okText and t or ""):lower()
            local yes = text:match("%S") == nil or text:find("headbutt", 1, true) ~= nil
            if not yes then log("(At the tree, a question that isn't the Headbutt one - NO: " .. text .. ")") end
            Screen.answer(yes, press)
            answered = yes
            n, idle = n + 30, 0
        elseif State.script_running() then
            seen, idle = true, 0
            -- (A only while the script waits on its text: "A #MON could be
            -- in this tree.", "X did a HEADBUTT!", "Nope. Nothing..." - an A
            -- once it's over would start the question again)
            if ButtonWait.advance_text and ButtonWait.advance_text(Screen) then n = n + 1
            elseif ButtonWait.waiting() then n = n + ButtonWait.advance(press, "A")
            else emu.frameadvance(); n = n + 1 end
        else
            emu.frameadvance()
            n, idle = n + 1, idle + 1
            if seen and idle > 30 then
                if answered then return "nothing" end
                return "nothing", "declined"
            end
            if not seen and asked and idle > 90 then return "nothing", "no script" end
            if not seen and not asked and idle > M.PRESS_WAIT then
                -- (no script, no question, TryHeadbuttOW.no never ran: the A
                -- was dropped - again, only still facing the tree; the audit,
                -- 2026-11-15)
                if facing_index() ~= facing or not HEADBUTT_TREE[faced_collision()] then return "not a tree" end
                if tries >= M.PRESS_TRIES or (State.moving and State.moving()) then
                    log(string.format("(Headbutt: the A at the tree didn't take - %d presses, nothing happened.)", tries))
                    return "nothing", "no script"
                end
                tries, idle = tries + 1, 0
                press("A")
                n = n + 5
            end
        end
    end
    log("(Headbutt: the tree's script never finished - " .. n .. " frames.)")
    return "nothing", "stuck"
end

-- One Rock Smash at the faced rock (section 4 - docs/section4_draft.md piece
-- C): A, "This rock looks / breakable." "Want to use ROCK / SMASH?" - YES,
-- "used ROCK SMASH!", the rock goes - and on a RockMonMaps map a battle 40%
-- of the time. "encounter" (the battle has begun), "nothing" (smashed, no
-- battle), "no rock" (nothing stands on the faced tile - smashed already;
-- back on the next map load), "no rocksmash" (nobody knows it).
local ROCK_SMASH = 249
M.party_knows_rocksmash = function() return party_knows(ROCK_SMASH) end
function M.rocksmash_try(opts)
    opts = opts or {}
    if State.in_battle() then return "encounter" end
    if not party_knows(ROCK_SMASH) then return "no rocksmash" end
    if not settle(opts) then return "encounter" end
    local w = State.where()
    local v = World and World.DIRS and World.DIRS[State.facing()]
    if not v then return "no rock" end
    local live = State.people and State.people() or {}
    if not live[(w.x + v.dx) .. "," .. (w.y + v.dy)] then return "no rock" end
    jitter()
    if State.in_battle() then return "encounter" end
    press("A")
    local n, idle, seen, answered = 0, 0, false, false
    while n < 60 * 40 do
        if State.in_battle() then return "encounter" end
        if Screen.yes_no_waiting() and not answered then
            Screen.wait_yes_no(300)
            local okText, t = pcall(Screen.text)
            local text = (okText and t or ""):lower()
            local yes = text:match("%S") == nil or text:find("smash", 1, true) ~= nil
            if not yes then log("(At the rock, a question that isn't Rock Smash's - NO: " .. text .. ")") end
            Screen.answer(yes, press)
            answered = yes
            n, idle = n + 30, 0
        elseif State.script_running() then
            seen, idle = true, 0
            if ButtonWait.advance_text and ButtonWait.advance_text(Screen) then n = n + 1
            elseif ButtonWait.waiting() then n = n + ButtonWait.advance(press, "A")
            else emu.frameadvance(); n = n + 1 end
        else
            emu.frameadvance()
            n, idle = n + 1, idle + 1
            if seen and idle > 30 then return answered and "nothing" or "nothing", (not answered) and "declined" or nil end
            if not seen and idle > (M.PRESS_WAIT or 90) then return "nothing", "no script" end
        end
    end
    log("(Rock Smash: the rock's script never finished - " .. n .. " frames.)")
    return "nothing", "stuck"
end

-- Its ROM hooks only while it's in use (the "Field" hook group - data/memory.lua;
-- the speed check, 2026-11-11: always-on hooks slowed BizHawk's core ~10x).
for _, name in ipairs({"register_rod", "fish_cast", "headbutt_try"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("Field", f, ...) end
        return f(...)
    end
end

return M
