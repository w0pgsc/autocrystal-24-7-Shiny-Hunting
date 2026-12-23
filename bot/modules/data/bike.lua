-- bike.lua (lives in modules/data/)
-- The Bicycle. Getting on and off the way
-- a player does it from the Pack: START, PACK, Key Items, BICYCLE, USE. Not
-- SELECT - that holds the Old Rod (data/field_hunt.lua) and stays that way:
-- USE never touches wRegisteredItem. Buttons only - no RAM writes, no
-- savestates (the stream's rules).
--
-- What the game does (pret/pokecrystal):
--   * USE runs BikeFunction (engine/events/overworld.asm): .CheckEnvironment
--     - the map's environment TOWN or ROUTE (CheckOutdoorMap), CAVE or GATE,
--     and the tile under the player a floor tile (its CollisionPermission's
--     low nibble 0) - else "This isn't the time to use that!" in the Pack.
--     Then wPlayerState PLAYER_NORMAL -> Script_GetOnBike, PLAYER_BIKE ->
--     Script_GetOffBike (unless BIKEFLAGS_ALWAYS_ON_BIKE - Cycling Road).
--     The Pack and the START menu close and the script runs: loadvar
--     VAR_MOVEMENT (wPlayerState) first, then "<PLAYER> got on the
--     BICYCLE." and a waitbutton.
--   * Getting on also sets wMapMusic to MUSIC_BICYCLE - the radio's March
--     (data/radio.lua) is re-tuned after it (Walker.after_bike_on).
--   * Off by itself: entering an INDOOR, ENVIRONMENT_5 or DUNGEON map (map
--     setup's ResetSurfingOrBikingState, engine/overworld/map_setup.asm)
--     puts the player back on foot - CAVE and GATE keep the bike. So a walk
--     into a building, Sprout Tower or the Goldenrod Underground needs no
--     getting off. (review, 2026-11-15: Ilex Forest is CAVE in
--     data/maps/maps.asm, not DUNGEON - the bike stays on through it, and
--     Headbutt and Cut still work there.)
--   * On the bike every move the walker makes still works: steps (STEP_BIKE,
--     twice as fast), ledges (.TryJump runs for PLAYER_BIKE as for walking -
--     player_movement.asm's .Normal), warps, Cut (TryCutOW has no bike
--     check), fishing and Headbutt (no bike check either).
--
-- Its ROM hooks are in the "Bike" group, on only while on()/off() run (the
-- speed rule - data/memory.lua).

local M = {}

local Screen = require("data.screen")
local State, ButtonWait, World
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
-- (the same routines data/field_hunt.lua watches; pokecrystal11.sym)
local HOOKS = {
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput: the START menu takes input
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2: it's closed again
    pocket0 = rom(0x04, 0x4067),      -- Pack.ItemsPocketMenu
    pocket1 = rom(0x04, 0x4198),      -- Pack.BallsPocketMenu
    pocket2 = rom(0x04, 0x40A6),      -- Pack.KeyItemsPocketMenu
    pocket3 = rom(0x04, 0x40E8),      -- Pack.TMHMPocketMenu
    submenu = rom(0x04, 0x4235),      -- Pack.build_menu: the item's USE / SEL / QUIT
}
local A = {
    menuY = 0xCFA9,           -- wMenuCursorY
    menuItems = 0xD03E,       -- wMenuItemsList: the START menu's entries (count, then ids)
    curItem = 0xD106,         -- wCurItem: the item highlighted in a pocket
    curPocket = 0xCF65,       -- wCurPocket: 0 Items, 1 Balls, 2 Key Items, 3 TM/HM
    numKeyItems = 0xD8BC,     -- wNumKeyItems, then wKeyItems ($FF after)
    keyItems = 0xD8BD,
    playerState = 0xD95D,     -- wPlayerState: 0 walking, 1 bike, 2 skate, 4/8 surf
    environment = 0xD19A,     -- wEnvironment: the map's environment (1 TOWN .. 7 DUNGEON)
    playerTile = 0xD4E4,      -- wPlayerTileCollision: the tile under the player
    bikeFlags = 0xDBF5,       -- wBikeFlags: bit 1 BIKEFLAGS_ALWAYS_ON_BIKE
}
local INIT_X, NUM_ROWS, JOYPAD_FILTER = -7, -6, -1   -- the 2D menu block before wMenuCursorY
local SCROLL_BUTTONS = 0xC0
local STARTMENU_PACK = 2
local KEY_POCKET = 2
local USE_ROW = 1             -- MenuHeader_UnusableKeyItem (pack.asm): USE / SEL / QUIT -
                              -- the Bicycle's attributes are the rods' (CANT_TOSS, KEY_ITEM, ITEMMENU_CLOSE)
local ALWAYS_ON_BIT = 1
M.BICYCLE = 0x07              -- item_constants.asm
M.PLAYER_NORMAL, M.PLAYER_BIKE = 0, 1
-- Environments (map_data_constants.asm): BikeFunction gets on in TOWN,
-- ROUTE, CAVE, GATE; map setup keeps the bike in those same four.
local ENV = {TOWN = 1, ROUTE = 2, INDOOR = 3, CAVE = 4, ENVIRONMENT_5 = 5, GATE = 6, DUNGEON = 7}
local BIKE_ENV = {[1] = true, [2] = true, [4] = true, [6] = true}
M.ENV = ENV

local H = {}

-- setup(state, buttonWait, mem, world, logger): world is data/world.lua (its
-- maps' environments and the collision permission table).
function M.setup(state, buttonWait, mem, world, logger)
    State, ButtonWait, World = state, buttonWait, world
    M._mem = mem
    log = logger or print
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() H[name] = emu.framecount() end, "Bike " .. name, nil, "Bike")
        end
    end
end

local function r(a) return State.read8(a) end
local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function fired(name)
    local f = H[name]
    return f ~= nil and emu.framecount() - f >= 0
end
local function clear_hooks() for k in pairs(H) do H[k] = nil end end
local function real_script()
    if State.real_script then return State.real_script() end
    return State.script_running()
end

-- ------------------------------------------------------------ reading RAM

-- On the bike now (wPlayerState = PLAYER_BIKE).
function M.riding() return r(A.playerState) == M.PLAYER_BIKE end

-- The Bicycle in the Key Items pocket (wKeyItems): its place (1-based), or nil.
local function key_index(id)
    local n = r(A.numKeyItems)
    if n > 25 then return nil end          -- (MAX_KEY_ITEMS)
    for i = 0, n - 1 do
        local k = r(A.keyItems + i)
        if k == 0xFF then break end
        if k == id then return i + 1 end
    end
    return nil
end
function M.owned() return key_index(M.BICYCLE) ~= nil end

-- An environment (a name from the map data, or wEnvironment's number) where
-- BikeFunction lets you on - and map setup keeps you on.
function M.env_ok(env)
    if type(env) == "string" then env = ENV[env] end
    return BIKE_ENV[env] == true
end

-- Riding into this map (a world key) keeps the bike: TOWN, ROUTE, CAVE,
-- GATE. (INDOOR, ENVIRONMENT_5, DUNGEON put you off on arrival.)
function M.keeps(map)
    local m = World and World.map(map)
    return m ~= nil and M.env_ok(m.env)
end

-- Whether the game lets you on here - BikeFunction's .CheckEnvironment as
-- reads: the map's environment (the data's for `map`; standing on it, the
-- game's own wEnvironment too) and, standing on it, the tile under the
-- player a floor tile (permission low nibble 0, world.lua's PERM). map nil:
-- the map we're on.
function M.allowed(map)
    local here = State.where and State.where().map
    map = map or here
    if map and World and World.map(map) and not M.env_ok(World.map(map).env) then return false end
    if map == nil or map == here then
        if not M.env_ok(r(A.environment)) then return false end
        local perm = World and World.PERM and World.PERM[r(A.playerTile)]
        if perm ~= nil and perm ~= 0 then return false end
    end
    return true
end

-- ------------------------------------------------------------ the Pack

local function menu_x() return r(A.menuY + INIT_X) end
local function menu_rows() return r(A.menuY + NUM_ROWS) end
local function menu_buttons() return r(A.menuY + JOYPAD_FILTER) end
local function menu_state()
    return string.format("menu column %d, rows %d, buttons %d", menu_x(), menu_rows(), menu_buttons())
end

local function to_row(row)
    for _ = 1, 10 do
        local cy = r(A.menuY)
        if cy == row then return true end
        press(cy < row and "Down" or "Up")
        frames(10)
    end
    return r(A.menuY) == row
end

-- B out of every menu: a text, the Pack, the START menu (field_hunt's).
local function back_out()
    H.menuClosed = nil
    for _ = 1, 8 do
        if fired("menuClosed") and not Screen.menu_waiting() and not ButtonWait.waiting() then break end
        press("B")
        frames(20)
    end
    frames(10)
end

-- The script after USE ("got on the BICYCLE.", a waitbutton) moved on until
-- it's over - B: there's no question in it.
local function sit_out(limit)
    local n = 0
    while State.script_running() and not State.in_battle() and n < (limit or 600) do
        n = n + ButtonWait.advance(press, "B")
    end
    frames(4)
end

-- START, PACK, Key Items, the Bicycle, USE - then wait for wPlayerState to
-- become `want`. true, or false and why (the screen logged).
local function use_bicycle(want, say)
    local function fail(why)
        local seen = Screen.text()
        back_out()
        say(string.format("(Couldn't %s the Bicycle: %s.%s)", want == M.PLAYER_BIKE and "get on" or "get off", why,
            (seen and seen ~= "") and (" On screen: " .. seen) or ""))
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

    -- START: PACK's row from the list the game builds as it opens.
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

    local function pack_open()
        return fired("pocket0") or fired("pocket1") or fired("pocket2") or fired("pocket3")
    end
    local ok, why = press_until("A", pack_open, function()
        return menu_x() == startX and r(A.menuY) == packRow
    end, "the Pack didn't open")
    if not ok then return fail(why) end
    frames(20)

    -- The Key Items pocket, the short way round (the Pack remembers its last one).
    for _ = 1, 4 do
        local p = r(A.curPocket)
        if p == KEY_POCKET and fired("pocket2") then break end
        H.pocket0, H.pocket1, H.pocket2, H.pocket3 = nil, nil, nil, nil
        local steps = (KEY_POCKET - p) % 4
        press((steps == 1 or steps == 2) and "Right" or "Left")
        for _ = 1, 40 do frames(1); if pack_open() then break end end
        frames(10)
    end
    if r(A.curPocket) ~= KEY_POCKET or not fired("pocket2") then return fail("couldn't get to the Key Items pocket") end

    -- The Bicycle: Up/Down checking wCurItem after every press.
    local on = false
    for _ = 1, 40 do
        local cur = r(A.curItem)
        if cur == M.BICYCLE then on = true; break end
        local target, here = key_index(M.BICYCLE), key_index(cur)
        if not target then break end
        press((here == nil or here > target) and "Up" or "Down")
        frames(8)
    end
    if not on then return fail("couldn't find it in the Key Items pocket") end
    frames(10)

    -- Its box: USE / SEL / QUIT (3 rows, right of the list, not scrolling).
    local listX = menu_x()
    H.submenu = nil
    local function box_open()
        local x = menu_x()
        return fired("submenu") and menu_rows() == 3 and x ~= listX and x ~= 0 and menu_buttons() & SCROLL_BUTTONS == 0
    end
    ok, why = press_until("A", box_open, function()
        return menu_x() == listX and r(A.curItem) == M.BICYCLE
    end, "the USE / SEL box didn't open")
    if not ok then return fail(why) end
    frames(10)
    if r(A.curItem) ~= M.BICYCLE then return fail("the box is for another item") end
    if not to_row(USE_ROW) then return fail(string.format("couldn't get to USE (cursor on row %d)", r(A.menuY))) end
    local c = Screen.cursor()
    if c and c.word ~= "" and c.word:upper() ~= "USE" then return fail("the cursor is on " .. c.word .. ", not USE") end

    -- USE: the Pack closes and the script sets wPlayerState - or "This
    -- isn't the time to use that!" waits in the Pack (the bike not allowed
    -- here after all).
    local boxX = menu_x()
    -- (the box really still up, taking input, the ▶ where it was on USE - not
    -- the RAM it leaves behind once it's closed: the audit, 2026-11-15 - an A
    -- on "This isn't the time to use that!" closed it before it was read)
    local function box_still_up()
        if ButtonWait.waiting() or not Screen.menu_waiting() then return false end
        if menu_x() ~= boxX or r(A.menuY) ~= USE_ROW or not fired("submenu") then return false end
        if c then
            local now = Screen.cursor()
            return now ~= nil and now.x == c.x and now.y == c.y
        end
        return true
    end
    press("A")
    local n, textFor, again = 0, 0, 0
    while n < 600 do
        if State.in_battle() then return false, "a battle started" end
        if r(A.playerState) == want then break end
        if ButtonWait.waiting() then
            textFor = textFor + 1
            if textFor > 30 then return fail("the game said no") end
        else
            textFor = 0
        end
        -- (the A lost: the box still up on USE - once more, twice at most)
        if n == 60 and again < 2 and box_still_up() then
            again = again + 1; n = 0; press("A")
        end
        frames(1)
        n = n + 1
    end
    if r(A.playerState) ~= want then return fail("wPlayerState didn't change") end
    sit_out()
    if State.script_running() and not State.in_battle() then
        log("(The Bicycle's script didn't end - " .. Screen.text() .. " - pressing B.)")
        for _ = 1, 3 do
            if not State.script_running() then break end
            press("B"); frames(20)
        end
    end
    return true
end

-- Get on the Bicycle. opts.say(text) for the log, opts.why (shown: "62
-- steps"). true (already on: no press), or false and why.
-- NOT RUN IN THE GAME YET (2026-11-15) - the offline test's pretend Pack only.
function M.on(opts)
    opts = opts or {}
    local say = opts.say or log
    if M.riding() then return true end
    if not M.owned() then return false, "no Bicycle in the Key Items pocket" end
    if State.in_battle() then return false, "in a battle" end
    if State.surfing and State.surfing() then return false, "surfing" end
    if not M.allowed() then return false, "the game doesn't let you ride here" end
    say("Getting on the Bicycle" .. (opts.why and (" (" .. opts.why .. ")") or "") .. ".")
    local ok, why = use_bicycle(M.PLAYER_BIKE, say)
    if not ok then return false, why end
    return true
end

-- Get off it (the same way: USE again). true (on foot already: no press),
-- or false and why.
function M.off(opts)
    opts = opts or {}
    local say = opts.say or log
    if not M.riding() then return true end
    if r(A.bikeFlags) & (1 << ALWAYS_ON_BIT) ~= 0 then return false, "the game keeps you on the bike here" end
    if State.in_battle() then return false, "in a battle" end
    say("Getting off the Bicycle" .. (opts.why and (" (" .. opts.why .. ")") or "") .. ".")
    local ok, why = use_bicycle(M.PLAYER_NORMAL, say)
    if not ok then return false, why end
    return true
end

-- Its ROM hooks only while in use (the "Bike" hook group).
for _, name in ipairs({"on", "off"}) do
    local f = M[name]
    M[name] = function(...)
        local mem = M._mem
        if mem and mem.WithHookGroup then return mem.WithHookGroup("Bike", f, ...) end
        return f(...)
    end
end

return M
