-- radio.lua (lives in modules/data/)
-- The Pokemon March: Pokemon Music on the Pokegear radio doubles the
-- walking encounter rate on March days.
--
-- What the game does (pret/pokecrystal, checked 2026-11-15):
--   - The encounter check (engine/overworld/wildmons.asm,
--     ApplyMusicEffectOnEncounterRate) reads only wMapMusic: the March
--     (MUSIC_POKEMON_MARCH $51) or the Ruins of Alph signal ($4B) doubles
--     the step rate, the Lullaby ($50) halves it. Fishing and Headbutt
--     don't go through it.
--   - Pokemon Music is the station at knob 28 ("07.5": RadioChannels in
--     engine/pokegear/pokegear.asm - knob = 4 x the frequency - 2), only in
--     Johto (.InJohto: the Pokegear's player-icon landmark below
--     KANTO_LANDMARK $2F, or the Fast Ship $5F). Up turns the knob +2 (up to
--     80), Down -2 (down to 0) - AnimateTuningKnob, one step a press.
--   - The station's first line (BenMonMusic1 > StartPokemonMusicChannel,
--     engine/pokegear/radio.asm) plays the March when GetWeekday (wCurDay
--     mod 7, 0 = Sunday) is even - Sun, Tue, Thu, Sat - else the Lullaby,
--     through RadioMusicRestartDE: wMapMusic = that song and
--     wPokegearRadioMusicPlaying = the song's id.
--   - Leaving the Pokegear (ExitPokegearRadio_HandleMusic) keeps it then:
--     only RESTART_MAP_MUSIC ($FE) or ENTER_MAP_MUSIC ($FF - a knob with no
--     station, NoRadioMusic) bring the map's music back. So turning the
--     knob to an empty spot (30) before B is how the Lullaby is turned off.
--   - Battles keep it: the battle music is played without touching
--     wMapMusic (engine/battle/start_battle.asm PlayBattleMusic), and
--     reloadmapafterbattle (MAPSETUP_RELOADMAP > ForceMapMusic >
--     TryRestartMapMusic > RestartMapMusic) plays wMapMusic again - unless
--     a script ran dontrestartmapmusic first (not wild battles).
--   - Map changes end it: a warp's setup (MAPSETUP_WARP) runs
--     PlayMapMusicBike, doors/connections/falls run FadeToMapMusic - both
--     set wMapMusic to the new map's song (data/maps/setup_scripts.asm,
--     home/audio.asm). Getting on the bike sets wMapMusic = MUSIC_BICYCLE
--     (engine/events/overworld.asm .GetOnBike); getting off runs
--     PlayMapMusic. Tuning after mounting brings the March back (the
--     encounter check reads only wMapMusic): bike first, then the radio.
--   - Team Rocket in the Radio Tower (wStatusFlags2 bit 0) puts their
--     broadcast on every Johto station (PlayRadioShow): no March then.
--
--   M.march_day()   today is a March day (the game's weekday, a RAM read)
--   M.march_on()    wMapMusic is the March now
--   M.lullaby_on()  wMapMusic is the Lullaby now
--   M.ensure(opts)  the March on: START > POKeGEAR > Right to the radio card
--                   > Up/Down to knob 28 > B out. true when the March plays
--                   after it ("already playing": true with nothing pressed).
--                   false (and why) with nothing pressed on a Lullaby day,
--                   without the Radio Card, with Team Rocket in the tower, or
--                   where it found no signal before. Never leaves the
--                   Lullaby (or any other station's song) on: tuned to 30
--                   before B. On a Lullaby day with the Lullaby already on,
--                   it's turned off the same way.
--
-- Each Pokegear screen is told apart by the game's own routine for it (ROM
-- hooks, the "Radio" hook group - on only while M.ensure runs) and its RAM
-- (pokecrystal11.sym; Crystal 1.0 and 1.1 share them - the same addresses
-- data/callers.lua drives the phone card with). Nothing is written to RAM.

local M = {}

local Screen = require("data.screen")
-- (the same one play.lua set up and hooked - required after it)
local State, ButtonWait
local log = print

local function rom(bank, addr) return bank == 0 and addr or bank * 0x4000 + (addr - 0x4000) end
local HOOKS = {
    startMenu = rom(0x04, 0x6669),    -- StartMenu.GetInput: the START menu (re)opens for input
    menuClosed = rom(0x04, 0x6662),   -- StartMenu.ReturnEnd2: it's closed again
    gear = rom(0x24, 0x4BA9),         -- PokeGear.loop: every frame while the Pokegear is open
    radio = rom(0x24, 0x5112),        -- PokegearRadio_Joypad: every frame the radio card takes input
    musicStart = rom(0x24, 0x5854),   -- RadioMusicRestartDE: a station's song starts
    noStation = rom(0x24, 0x5888),    -- NoRadioStation: the knob's on no station (or no signal)
}
local A = {
    menuY = 0xCFA9,                   -- wMenuCursorY (the START menu's row, 1-based)
    menuItems = 0xD03E,               -- wMenuItemsList: the START menu's entries (count, then ids)
    gearState = 0xCF63,               -- wJumptableIndex: the Pokegear's state ($0C = the radio card's input)
    gearCard = 0xCF64,                -- wPokegearCard: 0 clock, 1 map, 2 phone, 3 radio
    knob = 0xD958,                    -- wRadioTuningKnob (0-80, even)
    gearFlags = 0xD957,               -- wPokegearFlags: bit 1 the Radio Card, bit 7 the Pokegear
    mapMusic = 0xC2C0,                -- wMapMusic: what the encounter check reads
    radioMusic = 0xC6DC,              -- wPokegearRadioMusicPlaying: the station's song id, $FE/$FF, or 0
    channelBank = 0xC6D9,             -- wPokegearRadioChannelBank: 0 = no station loaded
    landmark = 0xC6D8,                -- wPokegearMapPlayerIconLandmark (set as the Pokegear opens)
    curDay = 0xD4CB,                  -- wCurDay (GetWeekday: mod 7, 0 = Sunday)
    statusFlags2 = 0xD84D,            -- wStatusFlags2: bit 0 Team Rocket in the Radio Tower
}
M.ADDR = A
-- constants/music_constants.asm
M.MUSIC = {march = 0x51, lullaby = 0x50, ruins = 0x4B, bicycle = 0x13}
M.KNOB_MARCH = 28                     -- Pokemon Music, 07.5
M.KNOB_OFF = 30                       -- 08.0: no station - the map's song comes back on B
M.KNOB_MAX = 80
local RADIO_CARD, POKEGEAR_OWNED = 0x02, 0x80
local STARTMENU_POKEGEAR = 7          -- STARTMENUITEM_POKEGEAR (engine/menus/start_menu.asm)
local CARD_RADIO = 3
local STATE_RADIO = 0x0C              -- POKEGEARSTATE_RADIOJOYPAD
local KANTO_LANDMARK, LANDMARK_FAST_SHIP = 0x2F, 0x5F   -- constants/landmark_constants.asm
local ENTER_MAP_MUSIC = 0xFF

M.TRIES = 3              -- failures in a row before a pause
M.RETRY_MINUTES = 30     -- the pause
M.state = {}             -- this session: failures, maps without signal

function M.setup(state, buttonWait, mem, logger)
    State, ButtonWait = state, buttonWait
    M._mem = mem          -- (its hook group switched on around M.ensure)
    log = logger or print
    M.state = {}
    if mem then
        for name, addr in pairs(HOOKS) do
            mem.RegisterROMHook(addr, function() M._H[name] = emu.framecount() end, "Radio " .. name, nil, "Radio")
        end
    end
end
M._H = {}                -- hook name -> the frame it last ran on

local function r(a) return State.read8(a) end

-- ------------------------------------------------------------ reading it

-- The game's weekday (0 Sunday - 6 Saturday) as GetWeekday has it.
function M.weekday() return r(A.curDay) % 7 end

-- A March day: Sun, Tue, Thu, Sat (StartPokemonMusicChannel: weekday even).
function M.march_day()
    local d = M.weekday()
    return d % 2 == 0, d
end

function M.march_on() return r(A.mapMusic) == M.MUSIC.march end
function M.lullaby_on() return r(A.mapMusic) == M.MUSIC.lullaby end
function M.has_card() return r(A.gearFlags) & RADIO_CARD ~= 0 end
function M.rockets() return r(A.statusFlags2) & 0x01 ~= 0 end

-- The Pokegear's own Johto check (.InJohto), off the landmark it set as it
-- opened - only good while it's open.
local function in_johto_now()
    local lm = r(A.landmark)
    return lm < KANTO_LANDMARK or lm == LANDMARK_FAST_SHIP
end

-- ------------------------------------------------------------ driving it

local function frames(n) for _ = 1, n do emu.frameadvance() end end
local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end
local function recent(name, within)
    local f = M._H[name]
    if f == nil then return false end
    local d = emu.framecount() - f
    return d >= 0 and d <= (within or 3)
end
local function wait_for(cond, n)
    for _ = 1, n do
        if cond() then return true end
        emu.frameadvance()
    end
    return cond()
end
local function start_open() return (M._H.startMenu or -1) > (M._H.menuClosed or -1) end
local function in_gear() return recent("gear") or recent("radio") end
local function on_radio() return recent("radio") and r(A.gearCard) == CARD_RADIO and r(A.gearState) == STATE_RADIO end

-- Out of the Pokegear and the START menu: B until nothing's open (B leaves
-- the Pokegear from any card and closes the START menu - never picks
-- anything). true once closed.
local function back_out()
    for _ = 1, 16 do
        if in_gear() or start_open() or (ButtonWait and ButtonWait.waiting and ButtonWait.waiting()) then
            press("B")
            frames(20)
        else
            -- (between screens nothing runs for a moment: closed only if it stays so)
            local quiet = true
            for _ = 1, 40 do
                frames(1)
                if in_gear() or start_open() then quiet = false; break end
            end
            if quiet then return true end
        end
    end
    return not (in_gear() or start_open())
end

-- The knob to want, one press at a time (each press is one step of 2 -
-- the Pokegear's repeat waits 15 frames); read back after each. true once
-- it's there.
local function tune_to(want)
    for _ = 1, 50 do
        local k = r(A.knob)
        if k == want then return true end
        press(k < want and "Up" or "Down")
        frames(6)
    end
    return r(A.knob) == want
end

local function screen_text()
    local ok, t = pcall(Screen.text)
    return ok and t or "?"
end

-- To the radio card: START, POKeGEAR, Right until the radio card takes
-- input (past the Map and Phone cards if they're owned). Standing in the
-- overworld (the caller checked). true, or false, why and what was on
-- screen (backed out).
local function open_radio()
    local function fail(why) local text = screen_text(); back_out(); return false, why, text end
    -- standing still first (a step into grass mid-menu starts a battle)
    for _ = 1, 120 do
        if not State.moving or not State.moving() then break end
        frames(1)
    end
    for k in pairs(M._H) do M._H[k] = nil end
    press("Start")
    if not wait_for(function() return recent("startMenu", 600) end, 120) then
        return fail(State.script_running() and "a script started (a phone call?)" or "the START menu didn't open")
    end
    frames(10)
    local row = nil
    local count = r(A.menuItems)
    if count >= 1 and count <= 10 then
        for k = 1, count do if r(A.menuItems + k) == STARTMENU_POKEGEAR then row = k end end
    end
    if not row then return fail("no POKeGEAR in the START menu") end
    for _ = 1, 12 do
        local cy = r(A.menuY)
        if cy == row then break end
        press(cy < row and "Down" or "Up")
        frames(4)
    end
    if r(A.menuY) ~= row then return fail("couldn't get the cursor onto POKeGEAR") end
    press("A")
    -- (the Clock card quits on A/B/START - the A above is let go long before
    -- the Pokegear has loaded; only Right is pressed on it)
    if not wait_for(function() return recent("gear") end, 300) then return fail("the Pokegear didn't open") end
    for _ = 1, 8 do
        if wait_for(on_radio, 40) then break end
        if r(A.gearCard) < CARD_RADIO then press("Right") end
    end
    if not on_radio() then return fail("couldn't get to the radio card") end
    return true
end

-- What the radio plays: "march", "lullaby", "none" (no song started - the
-- knob passed an empty spot on the way and the station's first line is
-- still printing, or no station), or "other" (another station's song, or
-- Team Rocket's broadcast).
local function playing()
    local rm = r(A.radioMusic)
    if rm == M.MUSIC.march and r(A.mapMusic) == M.MUSIC.march then return "march" end
    if rm == M.MUSIC.lullaby then return "lullaby" end
    if rm == ENTER_MAP_MUSIC or rm == 0 or rm == 0xFE or r(A.channelBank) == 0 then return "none" end
    return "other"
end
local function settled()
    local rm = r(A.radioMusic)
    return rm == M.MUSIC.march or rm == M.MUSIC.lullaby
end

local SONG_FRAMES = 60 * 10   -- the station's first line and its song: a second or two

-- The knob off any station (30), so B brings the map's song back. true
-- once the radio's quiet.
local function silence()
    if not tune_to(M.KNOB_OFF) then return false end
    return wait_for(function() return r(A.radioMusic) == ENTER_MAP_MUSIC or recent("noStation", 60) end, 120)
end

local function today() return os.date("%Y-%m-%d") end

-- The checks that need no button (RAM reads only): true, ok, why - stop
-- there and return ok, why; or false, offOnly, key - go on and press.
local function precheck(opts)
    if not State then return true, false, "not set up" end
    if M.march_on() then return true, true, "already playing" end
    if State.in_battle() then return true, false, "in a battle" end
    if State.script_running() then return true, false, "a script is running" end
    local gf = r(A.gearFlags)
    if gf & POKEGEAR_OWNED == 0 then return true, false, "no Pokegear" end
    if gf & RADIO_CARD == 0 then return true, false, "no Radio Card" end
    local marchDay = M.march_day()
    local offOnly = not marchDay and M.lullaby_on()
    if not marchDay and not offOnly then return true, false, "a Lullaby day (Mon, Wed, Fri)" end
    if marchDay and M.rockets() then return true, false, "Team Rocket has the Radio Tower (their broadcast on every station)" end
    local johto = opts.in_johto
    if type(johto) == "function" then johto = johto() end
    if johto == false then return true, false, "outside Johto (no signal)" end
    local key = State.where and State.where().map or "?"
    M.state.noSignal = M.state.noSignal or {}
    if M.state.noSignal[key] and not offOnly then return true, false, "no signal on this map (seen before)" end
    if not opts.force and M.state.pauseUntil and os.time() < M.state.pauseUntil then
        return true, false, "paused after failures"
    end
    return false, offOnly, key
end

-- The March on (see the top). opts.say: the log; opts.force: past the
-- failure pause; opts.in_johto: false (or a function returning false) -
-- skip without pressing anything. true, why; or false, why.
local function ensure(opts)
    opts = opts or {}
    local say = opts.say or log
    local stop, offOnly, key = precheck(opts)
    if stop then return offOnly, key end

    local function failed(why, text)
        M.state.fails = (M.state.fails or 0) + 1
        text = text or screen_text()
        back_out()
        if M.state.fails >= M.TRIES then
            M.state.fails = 0
            M.state.pauseUntil = os.time() + M.RETRY_MINUTES * 60
            say(string.format("(Radio: gave up - %s; on screen: %s. %d tries failed: not again for %d minutes.)",
                why, text, M.TRIES, M.RETRY_MINUTES))
        else
            say(string.format("(Radio: gave up - %s; on screen: %s.)", why, text))
        end
        return false, why
    end

    local opened, whyNot, shown = open_radio()
    if not opened then return failed(whyNot, shown) end
    if not in_johto_now() then
        M.state.noSignal[key] = true
        -- (review, 2026-11-15: a menu left open would eat the walker's
        -- steps - counted as a failure, like the March path)
        if not back_out() then return failed("outside Johto (no signal) and the menus didn't close") end
        return false, "outside Johto (no signal)"
    end
    if offOnly then
        say("Turning the radio's Lullaby off (it halves the encounters).")
        local text = screen_text()
        if not silence() then return failed("couldn't turn the knob off Pokemon Music", text) end
        -- (the audit, 2026-11-15: a menu left open would eat the walker's
        -- steps - counted as a failure, like the March and outside-Johto paths)
        if not back_out() then return failed("the Lullaby is off but the menus didn't close") end
        if M.lullaby_on() then return failed("the Lullaby still played after leaving the Pokegear") end
        M.state.fails = 0
        return false, "the Lullaby is off (a Lullaby day)"
    end

    say(string.format("Tuning the Pokegear radio to Pokemon Music (07.5) - the Pokemon March doubles the walking encounters (knob %d now).", r(A.knob)))
    if not tune_to(M.KNOB_MARCH) then
        local k, text = r(A.knob), screen_text()
        silence()
        return failed(string.format("couldn't turn the knob to %d (it's at %d)", M.KNOB_MARCH, k), text)
    end
    -- (the station's first line prints, then its song starts: the March or
    -- the Lullaby - anything else only shows once the wait is over)
    wait_for(settled, SONG_FRAMES)
    local what = playing()
    if what ~= "march" then
        -- (the day turned at midnight, a broadcast took over, or no song:
        -- nothing left on but the map's own)
        local text = screen_text()
        silence()
        local closed = back_out()
        if r(A.mapMusic) == M.MUSIC.lullaby then
            return failed("the Lullaby kept playing after turning the knob off", text)
        end
        if what == "none" then return failed("Pokemon Music's song didn't start (in Johto)", text) end
        if not closed then return failed("the menus didn't close") end
        return false, what == "lullaby" and "the Lullaby played (the day turned?) - turned off" or
            "Pokemon Music played something else (a broadcast?) - turned off"
    end
    if not back_out() then return failed("the March plays but the menus didn't close") end
    if not M.march_on() then return failed("the March stopped when the Pokegear closed") end
    M.state.fails = 0
    if M.state.saidOn ~= today() then
        M.state.saidOn = today()
        say("The Pokemon March is on: twice the walking encounters until the next map change.")
    end
    return true, "tuned"
end

-- The Poke Flute station (Kanto, section 14 - Snorlax): 20.0, knob 78,
-- only outside Johto and with the Expansion Card (engine/pokegear/
-- pokegear.asm .PokeFluteRadio). Its song starts through
-- RadioMusicRestartDE like the March, so it stays on after B: wMapMusic =
-- MUSIC_POKE_FLUTE_CHANNEL ($40), what special SnorlaxAwake reads. Left on
-- (a map change ends it). true, or false and why. (2026-12-07)
M.KNOB_FLUTE = 78
M.MUSIC.flute = 0x40
local EXPN_CARD = 0x08                -- POKEGEAR_EXPN_CARD_F (3)
local function flute(say)
    say = say or log
    if r(A.mapMusic) == M.MUSIC.flute then return true, "already playing" end
    if State.in_battle() then return false, "in a battle" end
    if State.script_running() then return false, "a script is running" end
    if r(A.gearFlags) & EXPN_CARD == 0 then return false, "no Expansion Card" end
    local opened, whyNot, shown = open_radio()
    if not opened then return false, string.format("%s (on screen: %s)", tostring(whyNot), tostring(shown)) end
    say(string.format("Tuning the Pokegear radio to the Poke Flute (20.0) - knob %d now.", r(A.knob)))
    if not tune_to(M.KNOB_FLUTE) then
        local k = r(A.knob)
        back_out()
        return false, string.format("couldn't turn the knob to %d (it's at %d)", M.KNOB_FLUTE, k)
    end
    wait_for(function() return r(A.radioMusic) == M.MUSIC.flute end, SONG_FRAMES)
    if not back_out() then return false, "the Poke Flute plays but the menus didn't close" end
    if r(A.mapMusic) ~= M.MUSIC.flute then return false, "the Poke Flute isn't playing after the Pokegear closed" end
    return true, "tuned"
end
function M.flute(say)
    local mem = M._mem
    if mem and mem.WithHookGroup then return mem.WithHookGroup("Radio", flute, say) end
    return flute(say)
end

-- Its ROM hooks only while it's in use (the "Radio" hook group -
-- data/memory.lua; the speed check, 2026-11-11: always-on hooks slowed
-- BizHawk's core ~10x).
-- (the RAM-only checks first, outside the hook group: the hunt calls this
-- after every pace - review, 2026-11-15: no 6 hooks on and off each time
-- when it's already on, or a Lullaby day, or no Radio Card yet)
function M.ensure(opts)
    opts = opts or {}
    local stop, ok, why = precheck(opts)
    if stop then return ok, why end
    local mem = M._mem
    if mem and mem.WithHookGroup then return mem.WithHookGroup("Radio", ensure, opts) end
    return ensure(opts)
end

return M
