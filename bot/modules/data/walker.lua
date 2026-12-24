-- walker.lua (lives in modules/data/)
-- Walks the player somewhere in BizHawk: plans with world.lua from where
-- the game says we are (game_state.lua), then holds each direction until
-- the step happens and checks we landed where the plan said. Resume after interruptions when still on
-- track, otherwise plan from where we really are. At 1x, like a
-- player would: no savestates, nothing skipped.
--
-- Interruptions:
--   * a script (phone call, someone stopping you): its text is moved on
--     with B when the game waits for a button (button_wait.lua), until it
--     ends - B never says YES to anything;
--   * a wild battle: checked for a shiny first. A shiny stops the walk
--     (result "shiny") and nothing is pressed - it's yours (or the
--     catcher's). Anything else: RUN, as many tries as it takes - unless
--     it holds an item worth catching it for (M.item_catch, on walks that
--     may catch);
--   * a trainer battle: fought out by data/fighter.lua when M.fighter is
--     set (best move, best matchup); a loss stops the walk ("whiteout").
--     Without a fighter it stops the walk (result "trainer").
--   * after a battle, the lead (the first that isn't fainted) under
--     M.LOW_HP (30%) of its HP, or anyone with a status (poisoned...):
--     before the first badge, the nearest Pokemon Center wherever we are;
--     in a cave (or tower, forest...) a low lead with the others healthy
--     fights on, even if it faints; else a Center within M.CENTER_NEAR
--     (150) steps - it goes there, heals and walks on; none that close -
--     the bag (data/bag.lua: Antidote etc., potions); still low or
--     poisoned - the nearest Center, however far. After a heal, the
--     town's Mart if the bag wants stock (data/mart.lua, M.mart).
--
-- Cut trees (section 3 on): with M.can_cut() true the plan may go through
-- a Cut tree - a "cut" move: face it, A, YES to "Want to use CUT?", the
-- script waited out, then the step. The tree grows back on every map load,
-- battle and menu, so every crossing cuts it again (and one still cut down
-- is just stepped onto). A tree that won't come down goes in
-- M.uncuttable: a wall for every walk after that, the other trees still cut.
--
-- The Bicycle (section 3 on, M.bike): on it before a plan of M.BIKE_STEPS+
-- steps outdoors (or any, opts.bike = true - the hunt), from the Pack;
-- the game itself puts you off going indoors.
--
-- Safety: on arriving in each map the walker checks the map data against
-- the game's own collision for the tiles around the player
-- (wPlayerTileCollision and wTileDown/Up/Left/Right); a mismatch stops it
-- (result "data") rather than walk on a wrong map. (A Cut tree the data
-- has that's cut down in the game is no mismatch.)

local M = {}
local okBudget, Budget = pcall(require, "data.frame_budget")
if not okBudget then Budget = {} end
Budget.lap = Budget.lap or function() end

local World, State, ButtonWait
local log = print

-- In-battle menu cursor (wMenuCursorY/X): RUN is row 2, column 2.
local MENU_CURSOR_Y, MENU_CURSOR_X = 0xCFA9, 0xCFAA
local RUN_CURSOR = {y = 2, x = 2}
-- LoadBattleMenu (09:4EF2): runs as the FIGHT/PKMN/PACK/RUN menu opens -
-- the same hook wild.lua uses. Until it has, the cursor bytes are stale.
local LOAD_BATTLE_MENU = 0x9 * 0x4000 + (0x4EF2 % 0x4000)
local menuOpened = false
local ENEMY_DVS = 0xD20C
local ENEMY_SPECIES, ENEMY_LEVEL = 0xD206, 0xD213   -- wEnemyMon: species, level
local TEMP_WILD = 0xD22E
local ENEMY_ITEM = 0xD207
-- The game's collision under and around the player (walk_loop.lua's check).
local STANDING_TILE, TILE_DOWN = 0xD4E4, 0xC2FA
-- wTileDown/Up/Left/Right (0xC2FA-0xC2FD, pokecrystal11.sym): the tile next
-- to the player each way - GetMovementPermissions refreshes them, and the
-- Cut script calls it right after the tree comes down.
local TILE_AT = {Down = 0, Up = 1, Left = 2, Right = 3}
-- TryCutOW's checks: a party Pokemon (not an egg) knows CUT (move 15), and
-- the Hive Badge (wJohtoBadges 0xD857 bit 1).
local CUT_MOVE, HIVE_BIT = 15, 1
local PARTY_COUNT, PARTY_SPECIES, PARTY_MON1, PARTY_MON_LEN, EGG = 0xDCD7, 0xDCD8, 0xDCDF, 0x30, 0xFD

M.stepsTaken = 0
M.plans_reused = 0
M.plans_detoured = 0
M.plans = 0          -- plans made (1 per walk + every re-plan)
-- The last moves, for the log when something goes wrong: {map, x, y (where
-- it ended up), dir, kind, planned "x,y", result}.
M.trail = {}
local function remember(mv, r)
    local w = State.where()
    table.insert(M.trail, {map = w.map, x = w.x, y = w.y, dir = mv.dir, kind = mv.kind, plan = mv.x .. "," .. mv.y, r = r})
    if #M.trail > 12 then table.remove(M.trail, 1) end
end
function M.trail_text()
    local t = {}
    for _, e in ipairs(M.trail) do
        t[#t + 1] = string.format("%s %s>%d,%d%s", e.dir, e.kind == "step" and "" or e.kind .. " ", e.x, e.y,
            (e.r == "ok") and "" or string.format(" [%s, planned %s]", e.r, e.plan))
    end
    return table.concat(t, "  ")
end
-- Trainers on this map who could see (x, y) - in any way, within sight -
-- with the way they face and whether their beaten flag is set.
function M.trainers_near(key, x, y, flag)
    local out = {}
    for _, o in ipairs(World.map(key).objs) do
        local ox, oy, move, otype, sight, script, beat = o[1], o[2], o[4], o[7], o[8], o[9], o[11]
        if otype == "TRAINER" and sight > 0 then
            local dx, dy = x - ox, y - oy
            if (dx == 0 and dy ~= 0 and math.abs(dy) <= sight) or (dy == 0 and dx ~= 0 and math.abs(dx) <= sight) then
                out[#out + 1] = string.format("%s at %d,%d (%s, sight %d, %s)", script, ox, oy, move, sight,
                    beat == "" and "no beaten flag" or (flag(beat) and "flag says beaten" or "not beaten"))
            end
        end
    end
    return out
end
M.BUILD = "73 (TMs taught as soon as they help - before any walk step, not only between hunt rounds; a TM teach waits out the closing START menu's script, not taken for a phone call; GIVE presses through its texts - held items really given; a caught one's item fetched from any box, a full party and box made room for; 72 never a shiny it can't catch: before any step, the balls the hardest needed one can take and room for a catch - else a Mart / a box change first; no waits for a human; 71 never stuck: a progress guard, a recovery and the bot run again - only Stop or the end ends it; settled before the Start menu, no silent waits for someone not in the way; 70 no crash when a Center visit shrinks the party; easy sleeping targets: balls at once, no weakening; a transformed Ditto caught at its own catch rate; balls restocked before story steps when low and the money is there; balls: the cheapest within a throw of the best - Great Balls for the hard ones, 20 kept where sold; the trapper must know Mean Look or still be under its level; the trapper leads for Teleport / Roar / Whirlwind users too, and for a wild Game Corner prize - Abra on Route 35; a catch that fills the box ends the round - boxes changed before the next catch; a full party and box: no ball thrown at all, no errand walks before the box change; the Pack list coming back after USE means not thrown; fainted while running: NO first - the game's own escape - and never the trapper sent in; FIGHT read right by the battle watchdog; testing catches a wild Abra too - the prize count drops; menu audit: every PC, run, switch, move, Pack, Mart, item, Headbutt, bike, radio and contest press checked by what the screen shows; balls and potions in battle: A until USE shows, then until it's gone; the starter soft-reset for a shiny in Elm's lab - stream; TM/HM teaching: A on USE again until the box is gone; review fixes: Cut fetch reads World.can_cut, HM slave never leads, sure one-shots, no self-KO recoil; HM slave: always in the party from section 2 - a trainee bumps a specialist; fetched when a Cut tree is in the way; regular stand-in while testing; fights: Tackle before Take Down when it knocks it out as fast; training: a low trainee is healed in caves too; overlay: MONEY FROM the section's source - Joey, Paras, Ralph; TARGET: EVERY SHINY CAUGHT - EVOLVING / ON TO the leader; training: a Center when the trainee faints - story and idle levelling too; no risky \"not worth it\" runs; the cave line said once)"   -- shown by walk_test, to tell a reload took

M.LOW_HP = 0.30       -- the lead under this share of its HP gets healed
M.CENTER_NEAR = 150   -- a Pokemon Center this many steps away is worth the walk (else potions)
M.HEALTHY = 0.50      -- in a cave, the others all over this: the lead fights on
-- One fainted: a Center only when fewer than
-- M.CORE_NEEDED of the core are over M.CORE_HP - the core: the starter, the
-- specialists, the catcher once it's done levelling (M.core_slots(party) ->
-- {[slot] = true}, set by play; without it, everyone counts).
M.CORE_HP = 0.70
M.CORE_NEEDED = 2
M.core_slots = nil
-- Switch-training (opts.trainee): the partner who comes in to finish the
-- fights (M.partner_slot() -> its party slot, set by play) is looked after
-- too - under M.LOW_HP it heals like a low lead.
M.partner_slot = nil
M.CENTER_BEFORE_BADGE = true   -- no badges yet: always the Center (Cherrygrove and Violet are close)

-- mem: data/memory.lua (for the battle menu hook), already set to Crystal's
-- ROM bank address (Mem.SetRomBankAddress("Crystal")).
-- M.fighter: data/fighter.lua, set up - then trainer battles are fought.
-- M.bag: data/bag.lua, set up - then a status is cured after battles and a
-- low lead healed. M.mart: data/mart.lua - then it shops after a heal.
M.fighter = nil
M.bag = nil
M.mart = nil
M.teamer = nil      -- data/teamer.lua: after a heal, the party set to the team (PC, order)
-- Field healing (data/pc.lua field_heal: the healer's Milk Drink /
-- Softboiled): function(share, opts) -> times healed. Set by play; nil: none.
M.field_heal = nil
-- spare_slot(k) -> true: party member k may faint rather than get an
-- Antidote. nil: never.
M.spare_slot = nil
-- passengers() -> {[k] = true}: party members not on the team - a fresh
-- catch riding along till the next Center's PC. Their HP and status don't
-- send the bot to a Center. Set by play; nil: everyone counts.
M.passengers = nil
-- pickup(opts) -> true if it picked something up: on arriving in a map
-- (data/items.lua's near - set by play). nil: nothing is picked up.
M.pickup = nil
-- A PP trip's reason still there right after its Center visit: the Center
-- can't fix it - not again for this long (seconds; no loop). M.ppHealed:
-- {why, at}, set only then.
M.PP_RETRY_SECONDS = 120
M.ppHealed = nil
-- Walking right past a Pokemon Center: within
-- M.TOPUP_DOOR steps of a Center's door, with the lead under M.TOPUP_LEAD of
-- its PP or HP or anyone else under M.TOPUP_OTHERS (or fainted), it goes in
-- anyway.
-- M.TOPUP_MAX_STEPS: the nurse no further than this (a door seen across a
-- fence is no top-up).
M.TOPUP_DOOR, M.TOPUP_LEAD, M.TOPUP_OTHERS = 2, 0.60, 0.50
M.TOPUP_MAX_STEPS = 14
-- A scene trigger that starts a cutscene this many times on one walk sends
-- us back (Route 32's Cooltrainer before the badge...): closed for the walk.
M.SCENE_HITS = 2
-- Whether (map, x, y) is a scene trigger's tile (a coord_event).
function M.on_scene_tile(map, x, y)
    local m = World.data.maps[map]
    for _, c in ipairs(m and m.coords or {}) do if c[1] == x and c[2] == y then return true end end
    return false
end
-- shiny_wanted(species) -> false: every copy the plan needs of it is caught
-- - the shiny is counted (on_shiny_skipped) and run from. nil: catch all.
M.shiny_wanted = nil
M.on_shiny_skipped = nil
-- can_cut() -> true: the walks may cut through Cut trees (set by play:
-- M.cut_usable, or its own rule). nil: as World.can_cut says - off unless
-- that's set. false from it: never on this walk.
M.can_cut = nil
-- screen: data/screen.lua (set by play) - then "Want to use CUT?" is
-- answered by its YES/NO helpers; without it, A once the box has sat
-- there a moment (YES is the default, as at the nurse).
M.screen = nil
M.CUT_TRIES = 2     -- A's script ran this many times, the tree still there: it goes in M.uncuttable
-- Cut trees that didn't come down ({["<map key> x,y"] = true}): walls on
-- every walk from then on, so the plans go round that one tree and still
-- cut the others - for the whole session, not just the walk (review,
-- 2026-11-15: Cut off for one walk only had every new walk open "Want to
-- use CUT?" at the same tree again, and turned it off for good trees too).
M.uncuttable = {}
-- Whether Cut works in the field now: a party Pokemon (not an egg) knows
-- CUT and the Hive Badge is set - TryCutOW's own two checks. RAM reads only.
-- The Hive Badge (Cut in the field needs it).
local function hive_badge()
    local _, bits = State.badges()
    return bits ~= nil and (bits >> HIVE_BIT) & 1 == 1
end
M.hive_badge = hive_badge
-- cut_fetch(opts) -> true: a Cut user is in the party now (plan again);
-- a string: a stop (a shiny, a whiteout); false, why: couldn't. Set by
-- play (the HM slave from a Center's PC, Cut taught if needed). nil: never.
M.cut_fetch = nil
M.CUT_FETCH_SAVES = 120       -- steps the way through a Cut tree must save to be worth a Center trip
M.CUT_FETCH_RETRY = 600       -- seconds before trying again after a fetch that failed
M.PEOPLE_WAITS = 40           -- plans waited (a second each) for someone in the only way
M.cutFetchFailed = nil
function M.cut_usable()
    if not hive_badge() then return false end
    local n = State.read8(PARTY_COUNT)
    if n > 6 then return false end
    for i = 0, n - 1 do
        if State.read8(PARTY_SPECIES + i) ~= EGG then
            local base = PARTY_MON1 + i * PARTY_MON_LEN
            for k = 2, 5 do if State.read8(base + k) == CUT_MOVE then return true end end
        end
    end
    return false
end
-- Whirlpool can be used (TryWhirlpoolOW): the Glacier Badge and a party
-- Pokemon (not an egg) with WHIRLPOOL. World.can_whirlpool is this.
local WHIRLPOOL_MOVE, GLACIER_BIT = 250, 6
function M.whirl_usable()
    local _, bits = State.badges()
    if not (bits ~= nil and (bits >> GLACIER_BIT) & 1 == 1) then return false end
    local n = State.read8(PARTY_COUNT)
    if n > 6 then return false end
    for i = 0, n - 1 do
        if State.read8(PARTY_SPECIES + i) ~= EGG then
            local base = PARTY_MON1 + i * PARTY_MON_LEN
            for k = 2, 5 do if State.read8(base + k) == WHIRLPOOL_MOVE then return true end end
        end
    end
    return false
end
-- Waterfall can be used (TryWaterfallOW): the Rising Badge and a party
-- Pokemon (not an egg) with WATERFALL. World.can_waterfall is this.
local WATERFALL_MOVE, RISING_BIT = 127, 7
function M.falls_usable()
    local _, bits = State.badges()
    if not (bits ~= nil and (bits >> RISING_BIT) & 1 == 1) then return false end
    local n = State.read8(PARTY_COUNT)
    if n > 6 then return false end
    for i = 0, n - 1 do
        if State.read8(PARTY_SPECIES + i) ~= EGG then
            local base = PARTY_MON1 + i * PARTY_MON_LEN
            for k = 2, 5 do if State.read8(base + k) == WATERFALL_MOVE then return true end end
        end
    end
    return false
end
-- Surf can be used (TrySurfOW): the Fog Badge and a party Pokemon (not an
-- egg) that knows SURF. World.can_surf is this - set by play.
local SURF_MOVE, FOG_BIT = 57, 3
function M.surf_usable()
    local _, bits = State.badges()
    if not (bits ~= nil and (bits >> FOG_BIT) & 1 == 1) then return false end
    local n = State.read8(PARTY_COUNT)
    if n > 6 then return false end
    for i = 0, n - 1 do
        if State.read8(PARTY_SPECIES + i) ~= EGG then
            local base = PARTY_MON1 + i * PARTY_MON_LEN
            for k = 2, 5 do if State.read8(base + k) == SURF_MOVE then return true end end
        end
    end
    return false
end
-- The Bicycle: M.bike is
-- data/bike.lua, set up - set by play; nil: never (sections 1-2 as before).
-- Before following a plan, on a map the game lets you ride on, with the
-- Bicycle in the Key Items and on foot: on it, when the plan has
-- M.BIKE_STEPS+ steps before the first map that takes it off again (indoors,
-- a DUNGEON - map setup does that by itself, so no getting off for those),
-- or opts.bike = true (the hunt's pacing: on whatever the length).
-- opts.bike = false: this walk on foot - off the bike first if on it. No
-- move the walker makes needs walking (ledges, warps, Cut: all on the bike -
-- data/bike.lua's notes). M.after_bike_on(opts) right after getting on:
-- the radio re-tunes the March (getting on sets the bike's music). A try
-- that failed: none again for M.BIKE_RETRY_SECONDS (the hunt calls go()
-- every pace - not the Pack every pace).
M.bike = nil
M.after_bike_on = nil
M.BIKE_STEPS = 50
M.BIKE_RETRY_SECONDS = 120
M.bikeFailedAt = nil
M.should_stop = nil -- the launcher's Stop button: true -> go() returns false, "stopped"
M.on_encounter = nil -- (species, level, atk, def, spe, spc DVs, shiny) for each wild one - the stream overlay
M.on_walk = nil      -- () between moves on the map - the launcher's autosave
function M.setup(world, state, buttonWait, mem, logger, fighter, bag, mart, teamer)
    World, State, ButtonWait = world, state, buttonWait
    M.fighter = fighter
    M.bag = bag
    M.mart = mart
    M.teamer = teamer
    log = logger or print
    mem.RegisterROMHook(LOAD_BATTLE_MENU, function() menuOpened = true end, "Walker Battle Menu")
    -- (the plans made ahead get their slices wherever a frame advances -
    -- data/warmup.lua's pump - but never in a battle: those have their own
    -- waits for it, and a shiny's opening has none)
    local okW, Warmup = pcall(require, "data.warmup")
    if okW and type(Warmup) == "table" then
        Warmup.gate = function() return not State.in_battle() end
    end
end

local function frames(n) for _ = 1, n do emu.frameadvance() end end
-- What the walker is doing or waiting for right now, and the tile it's
-- about - for data/position_watch.lua: a stand says what it was.
M.doing = nil
local function waiting(what, tile)
    M.doing = {what = what, map = tile and tile.map, x = tile and tile.x, y = tile and tile.y, at = os.time()}
end
-- (a script that isn't just the player turning on the spot - game_state's
-- real_script; a stand-in state without it: any script)
local function real_script()
    if State.real_script then return State.real_script() end
    return State.script_running()
end

local function press(btn, hold)
    for _ = 1, hold or 4 do joypad.set({[btn] = true}); emu.frameadvance() end
    emu.frameadvance()
end

-- Whether the game's collision around the player matches the map data.
-- (tiles the story changes - World.OPEN_IF's doors (the Hideout's office,
-- 2026-12-06: "tile 10,9 is 00 in the game, 07 in the data" stopped the
-- bot), WARP_FORCE's stairs - and whirlpools gone: not a wrong map)
local function story_tile(map, x, y, t)
    if t and (World.WHIRLPOOL or {})[t] then return true end
    local m = World.data and World.data.maps[map]
    local k = x .. "," .. y
    local name = m and m.name
    return name ~= nil and (((World.OPEN_IF or {})[name] or {})[k] ~= nil or ((World.WARP_FORCE or {})[name] or {})[k] ~= nil
        or ((World.WALLS_IF or {})[name] or {})[k] ~= nil or ((World.WALLS_UNTIL or {})[name] or {})[k] ~= nil)
end
local function data_matches()
    local w = State.where()
    local c = World.coll(w.map, w.x, w.y)
    if c == nil then return false, "no such tile in the data" end
    -- (a Cut tree in the data, cut down in the game - this walk cut it and
    -- nothing has grown it back yet: not a wrong map)
    local cutTree = World.CUT_TREE or {}
    if c ~= State.read8(STANDING_TILE) and not cutTree[c] and not story_tile(w.map, w.x, w.y, c) then
        return false, string.format("standing on %02X, data says %02X", State.read8(STANDING_TILE), c)
    end
    local around = {{0, 1}, {0, -1}, {-1, 0}, {1, 0}}
    for i, o in ipairs(around) do
        local t = World.tile(w.map, w.x + o[1], w.y + o[2])
        local g = State.read8(TILE_DOWN + i - 1)
        -- (off the map with no connection the game reads its border block: skip those)
        if t ~= nil and t ~= g and not cutTree[t] and not story_tile(w.map, w.x + o[1], w.y + o[2], t) then
            return false, string.format("tile %d,%d is %02X in the game, %02X in the data", w.x + o[1], w.y + o[2], g, t)
        end
    end
    return true
end

-- A shiny in the wild battle now? (DVs: Def, Spe, Spc 10, Atk 2/3/6/7/10/11/14/15.)
function M.enemy_shiny()
    local a, b = State.read8(ENEMY_DVS), State.read8(ENEMY_DVS + 1)
    local atk, def, spe, spc = a >> 4, a & 15, b >> 4, b & 15
    return def == 10 and spe == 10 and spc == 10 and (atk & 2) == 2
end

local function at_battle_menu()
    if not menuOpened then return false end
    local y, x = State.read8(MENU_CURSOR_Y), State.read8(MENU_CURSOR_X)
    return (y == 1 or y == 2) and (x == 1 or x == 2)
end

-- (the run's screen checks: data/screen.lua - M.screen, set by play. Each
-- press checked by what the screen shows and pressed again if it was lost,
-- not sent once and trusted - the audit, 2026-11-15: an A on RUN while the
-- menu wasn't taking input sat 20 s and was logged as "Can't escape!"; and
-- after a failed run the wild one knocked the lead out, "Use next
-- POKeMON?" sat unanswered and the next try drove the YES/NO and the party
-- menu as if they were the battle menu. Without M.screen: the cursor bytes
-- only, as before.)
-- The battle menu's own words under the â–¶ (the contest's PARKBALL too) -
-- the first word only: FIGHT has just one space before PKMN on the screen,
-- so the â–¶'s word on FIGHT reads "FIGHT PKMN".
local function cursor_word(Scr) local c = Scr.cursor(); return c and (c.word:upper():match("^%S+") or "") or "" end
local function battle_word(w) return w == "FIGHT" or w == "PKMN" or w == "PACK" or w == "RUN" or w:find("^PARKBALL") ~= nil end
local function battle_menu_up(Scr) return Scr.menu_waiting() and battle_word(cursor_word(Scr)) end

-- "Use next POKeMON?" up and waiting (the lead fainted on a turn the run
-- failed): YES - the cursor on it, A until the box is gone - then, in the
-- party menu after it (the game's forced pick: it can't be backed out of),
-- the first Pokemon that can still fight (not an egg, HP left), A until
-- the menu stops taking input. Every wait bounded. true, slot; false, why
-- (the box or the menu left as it is).
-- (onParty: the party list is up already - the game's escape try after NO
-- failed and it wants someone sent in; the stock-take run, 2026-12-08)
local function send_next(Scr, onParty)
    local text = Scr.text()
    if not onParty and not text:find("Use next") then return false, "a YES/NO I didn't expect (" .. text .. ")" end
    -- (not one the fighter keeps out of fights - the trapper - on a
    -- first pass, as its own pick does; review, 2026-11-15)
    local noFight = (M.fighter and M.fighter.no_fight) or {}
    local okM, mons = false, nil
    if M.fighter and M.fighter.party_mons then okM, mons = pcall(M.fighter.party_mons) end
    local slot = nil
    for pass = 1, 2 do
        for i = 1, math.min(State.read8(PARTY_COUNT), 6) do
            local mon = PARTY_MON1 + (i - 1) * PARTY_MON_LEN
            local hp = State.read8(mon + 0x22) * 256 + State.read8(mon + 0x23)
            local fp = okM and mons and mons[i] and mons[i].fp or ""
            if State.read8(PARTY_SPECIES + i - 1) ~= EGG and hp > 0 and (pass == 2 or not noFight[fp]) then slot = i; break end
        end
        if slot then break end
    end
    if not slot then return false, "no Pokemon left that can fight" end
    local yes = onParty == true
    for _ = 1, onParty and 0 or 4 do
        for _ = 1, 4 do
            if State.read8(MENU_CURSOR_Y) == 1 then break end
            press("Up"); frames(4)
        end
        if State.read8(MENU_CURSOR_Y) ~= 1 then return false, "couldn't get the cursor onto YES" end
        press("A")
        for _ = 1, 40 do
            if not Scr.yes_no_waiting() then yes = true; break end
            emu.frameadvance()
        end
        if yes then break end
    end
    if not yes then return false, "YES didn't take A" end
    -- The party menu: a menu taking input, no YES/NO.
    local up = false
    for _ = 1, 300 do
        if not State.in_battle() then return true, slot end
        if Scr.menu_waiting() and not Scr.yes_no() then up = true; break end
        emu.frameadvance()
    end
    if not up then return false, "the party menu didn't come up" end
    frames(6)
    for _ = 1, 12 do
        local at = State.read8(MENU_CURSOR_Y)
        if at == slot then break end
        press(at < slot and "Down" or "Up")
        for _ = 1, 20 do if State.read8(MENU_CURSOR_Y) ~= at then break end; emu.frameadvance() end
    end
    if State.read8(MENU_CURSOR_Y) ~= slot then return false, "couldn't move the party menu's cursor (pick one yourself)" end
    for _ = 1, 4 do
        press("A")
        for _ = 1, 40 do
            if not State.in_battle() or not Scr.menu_waiting() then return true, slot end
            emu.frameadvance()
        end
    end
    return false, "the party menu didn't take A (pick one yourself)"
end

-- "Use next POKeMON?" answered NO: in a wild battle that's the game's own
-- escape try, with no turn for the wild one (AskUseNextPokemon -
-- TryToRunAwayFromBattle) - better than sending someone in to take its
-- hits while we run (review, 2026-11-15). The cursor on NO, A until the box
-- is gone. true; false, why.
local function answer_no(Scr)
    if not Scr.text():find("Use next") then return false, "a YES/NO I didn't expect (" .. Scr.text() .. ")" end
    for _ = 1, 4 do
        for _ = 1, 4 do
            if State.read8(MENU_CURSOR_Y) == 2 then break end
            press("Down"); frames(4)
        end
        if State.read8(MENU_CURSOR_Y) ~= 2 then return false, "couldn't get the cursor onto NO" end
        press("A")
        for _ = 1, 40 do
            if not Scr.yes_no_waiting() then return true end
            emu.frameadvance()
        end
    end
    return false, "NO didn't take A"
end

-- Before driving the cursor: the battle menu itself up and taking input.
-- "Use next POKeMON?": answered (send_next). Another menu (the move list,
-- the Pack - a press that opened one): B, up to 3 times (B does nothing on
-- the battle menu itself). Then, a menu waiting that the walker's battle
-- menu hook opened, with no YES/NO: the battle menu, its â–¶ read wrong -
-- go by the cursor bytes as before rather than stop. Text in between
-- moved on with B. true; "over" (the battle ended); false, why.
local function ready_to_run(Scr)
    local n, backs, sends = 0, 0, 0
    while n < 600 do
        if not State.in_battle() then return "over" end
        if battle_menu_up(Scr) then return true end
        if Scr.yes_no_waiting() then
            if sends >= 5 then return false, "\"Use next POKeMON?\" kept coming back" end
            sends = sends + 1
            -- (NO first, twice: the game tries to run by itself - only then
            -- someone sent in)
            if sends <= 2 then
                local okN, whyN = answer_no(Scr)
                if not okN then return false, "the lead fainted: " .. tostring(whyN) end
                log("The lead fainted - NO to \"Use next POKeMON?\": the game's own escape try.")
                n = 0
                goto nextLook
            end
            local ok, why = send_next(Scr)
            if not ok then return false, "the lead fainted: " .. tostring(why) end
            local sp = State.read8(PARTY_SPECIES + why - 1)
            local nm = M.fighter and M.fighter.species_name and M.fighter.species_name(sp) or ("#" .. sp)
            log(string.format("The lead fainted - sent out %s (slot %d) and running on.", tostring(nm), why))
            n = 0
        elseif Scr.menu_waiting() and n >= 30 and sends < 5 and Scr.text():find("FNT") and not Scr.yes_no() then
            -- (the party list with a fainted one on it: the game wants
            -- someone sent in - our NO's escape try failed)
            sends = sends + 1
            local ok, why = send_next(Scr, true)
            if not ok then return false, "the lead fainted: " .. tostring(why) end
            local sp = State.read8(PARTY_SPECIES + why - 1)
            local nm = M.fighter and M.fighter.species_name and M.fighter.species_name(sp) or ("#" .. sp)
            log(string.format("The lead fainted and the escape failed - sent out %s (slot %d) and running on.", tostring(nm), why))
            n = 0
        elseif Scr.menu_waiting() and n >= 30 then
            if backs >= 3 then
                if at_battle_menu() and not Scr.yes_no() then
                    log("(The battle menu's cursor reads \"" .. cursor_word(Scr) .. "\" on screen - going by the cursor bytes.)")
                    return true
                end
                return false, "a menu that isn't the battle menu is up (" .. Scr.text() .. ")"
            end
            backs = backs + 1
            press("B"); frames(20)
            n = n + 25
        else
            n = n + ButtonWait.advance(press, "B")
        end
        ::nextLook::
    end
    return false, "the battle menu didn't come up (" .. Scr.text() .. ")"
end

-- A wild battle: shiny -> "shiny" (untouched); else run until it's over.
-- untilMenu: stop at the battle menu instead ("menu") - for fighting it.
-- atMenu: the battle menu is up already (the fighter handed it back to run).
-- fightOk: after CANT_RUN_LIMIT "Can't escape!"s in a row, whatever the
-- reason (a trap battle, a trapping move we don't read yet), say so, mark
-- the battle (fighter.cant_run - fighter.trapped() reads it) and return
-- "cantrun": the caller fights it out instead of pressing RUN forever.
M.CANT_RUN_LIMIT = 5
local function run_from_wild(untilMenu, atMenu, fightOk, mustCatch)
    local waited = 0
    local cantEscape = 0
    if not atMenu and M.fighter then M.fighter.cant_run = nil end
    if not atMenu then
        menuOpened = false
        -- The stream overlay's encounter list (species, level, DVs): as soon
        -- as the wild one is on screen - wEnemyMon holds this battle's once
        -- its species is wTempWildMonSpecies and it isn't the last one
        -- reported (the struct keeps the last battle's until then) - else
        -- at the battle menu at the latest.
        local reported, nonShiny = false, false
        local function report(atMenuNow)
            if reported or not M.on_encounter then return end
            local sp = State.read8(ENEMY_SPECIES)
            local a, b = State.read8(ENEMY_DVS), State.read8(ENEMY_DVS + 1)
            local key = sp .. ":" .. a .. ":" .. b .. ":" .. State.read8(ENEMY_LEVEL)
            -- (the key kept in a global: a run started again inside the same
            -- battle - data/supervisor.lua, a restart - mustn't report it
            -- again: the Discord post, the savestate, the stats, the pin;
            -- review, 2026-11-16)
            local lastKey = _G.AutocrystalLastEncounterKey
            if not atMenuNow and (sp == 0 or sp ~= State.read8(TEMP_WILD) or key == lastKey) then return end
            -- (at the menu the struct is this battle's: the same key is the
            -- same Pokemon - reported already)
            if atMenuNow and key == lastKey then reported = true; return end
            if atMenuNow and sp ~= State.read8(TEMP_WILD) then reported = true; return end
            reported, M.lastEncounterKey, _G.AutocrystalLastEncounterKey = true, key, key
            local shiny = M.enemy_shiny()
            nonShiny = not shiny
            local wanted = shiny and (mustCatch or not M.shiny_wanted or M.shiny_wanted(sp))
            pcall(M.on_encounter, sp, State.read8(ENEMY_LEVEL), a >> 4, a & 15, b >> 4, b & 15, shiny, wanted)
        end
        -- Text first ("Wild X appeared!"), up to the menu.
        -- (started inside a running battle - a restart: the battle menu was
        -- open before the hook was set, so it never fired and this waited
        -- its full 30 s; the action tests, 2026-12-15. The screen tells: the
        -- battle menu waiting, the â–¶ on FIGHT/PKMN/PACK/RUN - on at once.
        -- The move list, the Pack or the party list left open - a â–¶ on
        -- something else, the menu waiting half a second (the Pack's list
        -- runs its own loop: a second): B, up to 3 times - back to the
        -- battle menu, whose hook fires. A YES/NO ("Use next POKeMON?", a
        -- nickname), the list of moves to forget, or a list B doesn't close
        -- (the forced pick after a faint): left to the caller - the fighter
        -- and ready_to_run answer those. Never A or a cursor move on a menu
        -- it hasn't read.)
        local ScrW = M.screen
        local warm = package.loaded["data.warmup"]
        local other, backs = 0, 0
        while State.in_battle() and waited < 1800 do
            report(false)
            if at_battle_menu() then break end
            local c = ScrW and not ButtonWait.waiting() and ScrW.cursor()
            local word = c and cursor_word(ScrW) or ""
            if c and ScrW.yes_no() then
                if ScrW.menu_waiting() then break end
                emu.frameadvance(); waited = waited + 1
            elseif c and battle_word(word) then
                if ScrW.menu_waiting() then menuOpened = true; break end
                emu.frameadvance(); waited = waited + 1
            elseif c then
                other = other + 1
                if other >= (ScrW.menu_waiting() and 30 or 60) then
                    if backs >= 3 or ScrW.text():lower():find("forgotten") then break end
                    backs, other = backs + 1, 0
                    press("B"); frames(20); waited = waited + 20
                end
                emu.frameadvance(); waited = waited + 1
            else
                other = 0
                -- Most hunts flee without entering Fighter.fight. Use the
                -- wild intro, giving the menu and text prompts priority.
                if warm and nonShiny and waited % 3 == 0 and not ButtonWait.waiting()
                    and not (ScrW and ScrW.menu_waiting()) then warm.step(false) end
                waited = waited + ButtonWait.advance(press, "B")
            end
        end
        if not State.in_battle() then return "over" end
        report(true)
        if M.enemy_shiny() then return "shiny" end
    end
    if untilMenu then return "menu" end
    local Scr = M.screen
    for attempt = 1, 10 do
        frames(10)   -- (the menu takes buttons a moment after it opens)
        if Scr then
            local ready, why = ready_to_run(Scr)
            if ready == "over" then frames(30); return "over" end
            if not ready then
                log("(Running: " .. tostring(why) .. " - leaving the battle as it is.)")
                return "stuck"
            end
        end
        -- To RUN: down a row, right a column, then A.
        local tries = 0
        while State.in_battle() and tries < 12 do
            local y, x = State.read8(MENU_CURSOR_Y), State.read8(MENU_CURSOR_X)
            if y == RUN_CURSOR.y and x == RUN_CURSOR.x then break end
            press(y < RUN_CURSOR.y and "Down" or x < RUN_CURSOR.x and "Right" or y > RUN_CURSOR.y and "Up" or "Left")
            frames(4)
            tries = tries + 1
        end
        if not State.in_battle() then frames(30); return "over" end
        -- (A only on RUN - not on whatever the cursor stopped at after 12
        -- tries: that opens FIGHT/PKMN/PACK - the audit, 2026-11-15)
        -- (the screen's â–¶ on another of the menu's words: the bytes are wrong)
        local onRun = State.read8(MENU_CURSOR_Y) == RUN_CURSOR.y and State.read8(MENU_CURSOR_X) == RUN_CURSOR.x
        if onRun and Scr then
            local w = ""
            for _ = 1, 20 do
                w = cursor_word(Scr)
                if w == "RUN" then break end
                emu.frameadvance()
            end
            onRun = w == "RUN" or not battle_word(w)
        end
        if not onRun then
            log("(Couldn't get the cursor onto RUN - trying again.)")
            goto again
        end
        menuOpened = false
        do
            -- (A until the menu stops taking input - the â–¶ still on RUN and
            -- the menu still waiting 40 frames on: the press was lost)
            local took = false
            for _ = 1, Scr and 4 or 1 do
                press("A")
                if not Scr then took = true; break end
                for _ = 1, 40 do
                    if not State.in_battle() or not Scr.menu_waiting() then took = true; break end
                    emu.frameadvance()
                end
                if took then break end
            end
            if not took then
                log("(RUN didn't take A - trying again.)")
                goto again
            end
        end
        -- Out ("Got away safely!"), or back at the menu ("Can't escape!"),
        -- or "Use next POKeMON?" (the lead fainted: the next try's
        -- ready_to_run answers it).
        waited = 0
        frames(20)
        while State.in_battle() and waited < 1200 do
            if at_battle_menu() then break end
            if Scr and Scr.yes_no_waiting() then break end
            waited = waited + ButtonWait.advance(press, "B")
        end
        if not State.in_battle() then
            frames(30)
            return "over"
        end
        if Scr and Scr.yes_no_waiting() then
            log("Can't escape! - and the lead fainted.")
        else
            cantEscape = cantEscape + 1
            if fightOk and M.fighter and cantEscape >= M.CANT_RUN_LIMIT then
                log(string.format("Can't escape! - %d times now: fighting it out instead.", cantEscape))
                M.fighter.cant_run = M.fighter.battle_key and M.fighter.battle_key() or true
                return "cantrun"
            end
            log("Can't escape! Trying again.")
        end
        ::again::
    end
    return "stuck"
end

-- Wait out a script (a phone call, a cutscene), moving its text on with B.
local function sit_out_script(limit)
    waiting("a script to end")
    local n, phone = 0, false
    local warm = package.loaded["data.warmup"]
    while State.script_running() and not State.in_battle() and n < (limit or 3600) do
        if not phone and ButtonWait.incoming_call and ButtonWait.incoming_call(State.read8) then
            phone = true
            M.callAt = os.time()        -- (data/position_watch.lua: a stand that was a phone call says so)
            if warm then warm.begin_call() end
        end
        -- (a question in a call - Mom's "What about money? / Should I save it?", once a
        -- new game: answered as story.lua answers it, NO without a rule; nobody
        -- did, and the call stood there till the limit)
        if M.screen and M.screen.yes_no_waiting() then
            local St = package.loaded["data.story"]
            local known = type(St) == "table" and St.answer and St.screen_text
            local text = known and St.screen_text() or M.screen.text()
            local yes = known and St.answer(text) or false
            log(string.format("(A question in a script: %s - %s.)", text, yes and "YES" or "NO"))
            M.screen.answer(yes, press)
            n = n + 15
        elseif phone and M.screen and not M.screen.menu_waiting() and not M.screen.yes_no() then
            -- A held button speeds letters. Alternate for a fresh edge
            -- even on the first frame of an unannounced waitbutton.
            if warm and Budget.enabled then warm.step(false, "Joey") end
            joypad.set({[n % 2 == 0 and "B" or "A"] = true})
            emu.frameadvance()
            n = n + 1
        elseif ButtonWait.advance_text and ButtonWait.advance_text(M.screen, true) then
            n = n + 1
        else
            -- Rematch flags can change during the call. Recheck while
            -- ringing or waiting for the script, never ahead of a prompt.
            if warm and n % 3 == 0 and not ButtonWait.waiting() and M.screen
                and not M.screen.menu_waiting() then warm.step(false) end
            n = n + ButtonWait.advance(press, "B")
        end
    end
    if State.script_running() and not State.in_battle() then
        log("(A script didn't end in " .. ((limit or 3600) // 60) .. " s - pressing B to back out of whatever is open.)")
        pcall(function()
            local w = State.where() or {}
            local mapName = w.map and World and World.data and World.data.maps[w.map] and World.data.maps[w.map].name or tostring(w.map)
            local rd = State.read8
            local text = ""
            local St = package.loaded["data.story"]
            if type(St) == "table" and St.screen_text then local okT, t = pcall(St.screen_text); if okT and t then text = t end end
            log(string.format("(The script: %s %s,%s facing %s, mode %d running %d, script %02X:%02X%02X, d436 %d - screen: %s)",
                mapName, tostring(w.x), tostring(w.y), tostring(State.facing and State.facing() or "?"),
                rd(0xD437), rd(0xD438), rd(0xD439), rd(0xD43B), rd(0xD43A), rd(0xD436), text ~= "" and text or "(no text)"))
            local src = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
            local dir = src:match("^(.*)/modules/data/[^/]+$")
            if dir then
                local path = dir .. "/autosaves/script_stuck_" .. os.date("%Y-%m-%d_%H-%M-%S") .. ".State"
                savestate.save(path)
                log("(Saved as " .. path .. ")")
            end
        end)
        for _ = 1, 3 do
            if not State.script_running() or State.in_battle() then break end
            press("B"); frames(20)
        end
    end
    -- The interruption loop checks for another script or a battle immediately.
end

-- A shiny (the battle menu is up): opts.catch - catch it (fighter.fight
-- with catch: sleep it, weaken it safely, balls); else stop ("shiny") and
-- leave it to the player. No balls left: stop too ("shiny"). Caught or not
-- is told by opts.count_owned() before and after. nil to walk on, or why to stop.
-- M.on_catch_result({species, level, shiny, outcome, balls}) after each:
-- outcome "caught" | "fainted" | "fled" | "lost" | "noballs" | "stuck" |
-- "stopped" (not catching) - the launcher's Discord message.
-- (item: a catch for its held item - M.item_catch - its id; nil otherwise)
local function tell_result(species, level, shiny, outcome, balls, item, last, phase)
    if M.on_catch_result then
        pcall(M.on_catch_result, {species = species, level = level, shiny = shiny, outcome = outcome, balls = balls or {}, item = item,
            phase = phase, nickname = last and last.nickname, namer = last and last.namer, entries = last and last.entries})
    end
end
-- forItem, itemWhy: a regular one caught only for what it holds (M.item_wanted)
-- - on_item_catch is told, not on_caught / on_shiny: it's no hunt catch, it
-- goes again at the PC.
local function handle_shiny(opts, notShiny, forItem, itemWhy)
    local say = opts.say or log
    if not (opts.catch and M.fighter) then
        if not notShiny then tell_result(State.read8(ENEMY_SPECIES), State.read8(ENEMY_LEVEL), true, "stopped") end
        return "shiny"
    end
    local species, level = State.read8(ENEMY_SPECIES), State.read8(ENEMY_LEVEL)
    local name = M.fighter.species_name(species)
    -- (never for a one-time Pokemon - opts.mustCatch, soft_reset's statics:
    -- run from the Red Gyarados and the reset brings it back, shiny again,
    -- for ever - the stock-take run, 2026-12-06)
    local wanted, phase = true, nil
    if not notShiny and not opts.mustCatch and M.shiny_wanted then
        wanted, phase = M.shiny_wanted(species, level, State.read8(ENEMY_DVS), State.read8(ENEMY_DVS + 1))
    end
    if not wanted then
        say(string.format("A SHINY %s (Lv %d) - every one needed is caught already: counted, not caught (the boxes would fill up). Running.", name, level))
        if M.on_shiny_skipped then pcall(M.on_shiny_skipped, species) end
        run_from_wild(false, true)
        tell_result(species, level, true, "notneeded")
        return nil
    end
    -- (a regular one - the testing switch, a role or item catch - with no
    -- ball in the bag: run at once, no sleep and weakening for nothing, and
    -- no "It's yours" from the fighter; the stock-take run, 2026-12-04:
    -- three Bellsprout fought to the last move with 0 balls in a row)
    if notShiny then
        local _, nBalls = State.balls()
        if (nBalls or 0) == 0 then
            say(string.format("A wild %s (Lv %d) - one I'm after, but no balls left: running.", name, level))
            if run_from_wild(false, true) == "stuck" then return "battle" end
            return nil
        end
    end
    if forItem then
        say(string.format("A wild %s (Lv %d) holding %s - catching it for the item.", name, level, itemWhy or ("item #" .. forItem)))
    elseif notShiny then
        say(string.format("A wild %s (Lv %d) - one I'm after. Catching it.", name, level))
    else
        say(string.format("A SHINY %s (Lv %d)! Catching it.", name, level))
    end
    local before = opts.count_owned and opts.count_owned()
    local mapBefore = State.where().map
    -- (and a one-time Pokemon - soft_reset's statics and gifts, opts.mustCatch
    -- - always the careful way: the Gold run's Lv 70 Lugia, 2026-12-13, was
    -- treated as a regular one - crit-risky Surfs knocked it out, no switch
    -- to one that weakens it safely, balls at full HP - nine resets without a catch)
    local r = M.fighter.fight({say = say, menuOpen = true, catch = true, regular = notShiny and not opts.shinyRoutine and not opts.mustCatch})
    local last = M.fighter.lastCatch or {}
    if r == "noballs" then
        tell_result(species, level, not notShiny, "noballs", last.balls, forItem)
        -- (a regular one - the testing switch, a role catch: no balls is
        -- no reason to stop the run and pause BizHawk as for a shiny - run
        -- from it, the bot buys balls on; review, 2026-11-14)
        say(string.format("Out of balls for the %s%s - running from it; balls are bought before the next step.",
            notShiny and "" or "SHINY ", name))
        if run_from_wild(false, true) == "stuck" then return "battle" end
        return nil
    end
    if r == "stuck" then tell_result(species, level, not notShiny, "stuck", last.balls, forItem); return "battle" end
    if r == "flee" then
        tell_result(species, level, not notShiny, "noballs", last.balls, forItem)
        if not notShiny then
            say(string.format("The SHINY %s can't be caught - the party and the PC box are full. Running; boxes are changed before the next step.", name))
        end
        if run_from_wild(false, true) == "stuck" then return "battle" end
        return nil
    end
    local after = opts.count_owned and opts.count_owned()
    -- (or the game asked for a nickname - only after a catch: a run started
    -- with the ball in the air counted "before" with the catch in already
    -- and said "got away" - the action tests, 2026-12-15)
    local caught = (before and after and after > before) or last.nicknamed == true
    tell_result(species, level, not notShiny,
        caught and "caught" or r == "lost" and "lost" or last.endHp == 0 and "fainted" or "fled", last.balls, forItem, last, caught and phase or nil)
    local what = notShiny and "" or "shiny "
    if caught then
        say(string.format("Caught the %s%s!", what, name))
    elseif r == "lost" then
        say(string.format("Lost the battle against the %s%s.", what, name))
    else
        say(string.format("The %s%s got away (or fainted) - not caught.", what, name))
    end
    if forItem then
        -- (play queues the TAKE and the release for the next Center's PC)
        if caught and M.on_item_catch then pcall(M.on_item_catch, species, forItem, level) end
    elseif notShiny and opts.on_caught then
        opts.on_caught(species, level, caught)
    elseif opts.on_shiny then
        -- (a testing catch outside the hunt - no on_caught there: the
        -- overlay is told as for a shiny)
        opts.on_shiny(species, level, caught)
    end
    if r == "lost" and State.where().map ~= mapBefore then return "whiteout" end
    return nil
end

-- Whatever stops walking: returns nil to go on, or a reason to stop.
-- opts.script(): runs a script (cutscene, someone talking) to its end -
-- the story's driver, which answers its questions; without it, its text is
-- moved on with B (which says NO to any question).
-- After each battle, standing still: 1-M.JITTER random frames (1.2's Wild
-- mode does the same, data/rng_enabler.lua) - so the walking, as regular
-- as it is, doesn't fall into step with the RNG from one encounter to the
-- next. 0 since 2026-11-20: the
-- hunt's pacing starts a new round after each battle instead, a random way
-- round (walk_loop's pacer) - the same insurance with no standing still.
-- M.battles counts the battles over (the hunt reads it).
M.JITTER = 0
M.battles = 0
local function jitter()
    if M.JITTER and M.JITTER > 0 then pcall(require("data.rng_enabler").enable_randomness, M.JITTER) end
end

local interruptions_inner
local function interruptions(opts)
    local battle = State.in_battle()
    local stop = interruptions_inner(opts)
    if battle and not State.in_battle() then
        M.battles = M.battles + 1
        -- (the "can't run" mark is that battle's only: left set, every wild
        -- one after was fought out - trapped() read it before RUN was even
        -- tried. The Gold evolve test, 2026-12-14: 182 battles, "#0 (Lv 0)")
        if M.fighter then M.fighter.cant_run = nil end
    end
    if battle and not State.in_battle() and stop == nil then jitter() end
    return stop
end

interruptions_inner = function(opts)
    for _ = 1, 10 do
        if State.in_battle() then
            local mode = State.read8(State.ADDR.battleMode)
            if mode == 2 and not M.fighter then return "trainer" end
            local fight = mode == 2
            local wild = mode ~= 2
            -- (a wild one that trapped ours - Mean Look, Spider Web, Wrap -
            -- can't be run from: RUN says "Can't escape!" forever. Fight it
            -- out. The stock-take run, 2026-12-08: a Golbat's Mean Look)
            -- (but a shiny, or one we're after, is caught, not fought: the
            -- catch below - a run started inside its battle, a restart, finds
            -- the trap on first. The action tests, 2026-12-15: started at
            -- "Can't escape!", Totodile knocked out the shiny Caterpie.)
            if not fight and M.fighter and M.fighter.trapped and M.fighter.trapped()
                and not M.enemy_shiny() and not M.wanted_catch(opts) then
                ;(opts.say or log)(M.fighter.cant_run and "Can't run from this one - fighting it out."
                    or "Trapped by the wild one (Mean Look, Spider Web or a bind) - can't run, fighting it out.")
                fight = true
            end
            if not fight and opts.fight_wild and M.fighter then
                -- (a wild one to fight - after the shiny check, which needs
                -- the battle menu up: the DVs are in by then - and only if
                -- the old Kill mode's rules say so: fighter.wild_verdict)
                local r = run_from_wild(true, nil, nil, opts.mustCatch)
                if r == "shiny" then
                    local stop = handle_shiny(opts)
                    if stop then return stop end
                    r = "over"
                end
                if r == "menu" then
                    -- (training while hunting - but this is one we're after: catch it, don't fight it;
                    -- or one holding an item worth catching it for)
                    local want = M.wanted_catch(opts)
                    local item, why = nil, nil
                    if not want then item, why = M.item_wanted(opts) end
                    if want or item then
                        local stop = handle_shiny(opts, true, item, why)
                        if stop then return stop end
                        r = "over"
                    end
                end
                if r == "menu" then
                    local party, active = M.fighter.party_mons()
                    local ok, why, kind = M.fighter.wild_verdict(party[active + 1], M.fighter.battle_mon(ENEMY_SPECIES), State.read8(0xC6F5))
                    -- (switch-training: the trainee needn't win it - a teammate
                    -- comes in; but not against a poisoner/sleeper/paralyzer:
                    -- the one coming in takes its free hit)
                    local lead = party[active + 1]
                    if type(opts.trainee) == "string" and lead and lead.fp ~= opts.trainee then
                        ok, kind = false, "lead"
                        why = (M.fighter.species_name(lead.species) or "?") .. " is in front, not the one in training"
                    end
                    if ok or (opts.trainee and kind ~= "status" and kind ~= "lead") or (M.fighter.trapped and M.fighter.trapped()) then
                        fight = true
                    else
                        ;(opts.say or log)(string.format("Not fighting the wild %s (Lv %d): %s - running.",
                            M.fighter.species_name(State.read8(ENEMY_SPECIES)), State.read8(ENEMY_LEVEL), why))
                        local r2 = run_from_wild(false, true, true)
                        if r2 == "cantrun" then goto next_round end
                        if r2 == "stuck" then return "battle" end
                    end
                end
            end
            if fight then
                local mapBefore = State.where().map
                -- (a trainer on a training trip - Joey while evolving or
                -- levelling: the trainee leads that fight too - opts.trainTrainer)
                local r, why = M.fighter.fight({say = opts.say or log, menuOpen = wild, wild = wild,
                    trainee = (wild or opts.trainTrainer) and opts.trainee, trainTrainer = (not wild) and opts.trainTrainer or nil,
                    minRate = wild and opts.minRate or nil})     -- (training: the spot's EXP a second - is a fight worth it)
                if r == "flee" then
                    ;(opts.say or log)("Running: " .. tostring(why) .. ".")
                    local r2 = run_from_wild(false, true, true)
                    if r2 == "cantrun" then goto next_round end
                    if r2 == "stuck" then return "battle" end
                    if opts.on_battle_over then opts.on_battle_over(State.read8(ENEMY_SPECIES), State.read8(ENEMY_LEVEL)) end
                    r = "fled"
                end
                if r == "lost" then
                    -- A battle the story lets you lose (the rival's in
                    -- Cherrygrove) goes on where it was; a real loss whites
                    -- out - to the last Pokemon Center.
                    local changed = false
                    for _ = 1, 600 do
                        if State.where().map ~= mapBefore then changed = true; break end
                        if ButtonWait.waiting() then ButtonWait.advance(press, "A") else emu.frameadvance() end
                    end
                    if changed then return "whiteout" end
                    ;(opts.say or log)("Lost - but this is a battle the story lets you lose. Going on.")
                end
                if r == "stuck" then return "battle" end
                if r ~= "fled" and opts.on_fight_over then opts.on_fight_over(mode == 2) end
            elseif State.in_battle() then
                local r = run_from_wild(opts.catch_species ~= nil or (opts.catch and (M.extra_catch ~= nil or M.item_catch ~= nil)), nil, true, opts.mustCatch)
                if r == "menu" then
                    -- (one we're after - opts.catch_species - and not got yet: catch it;
                    -- or one holding an item worth catching it for)
                    local want = M.wanted_catch(opts)
                    local item, why = nil, nil
                    if not want then item, why = M.item_wanted(opts) end
                    if want or item then
                        local stop = handle_shiny(opts, true, item, why)
                        if stop then return stop end
                        r = "shiny done"
                    else
                        r = run_from_wild(false, true, true)
                    end
                end
                if r == "shiny" then
                    local stop = handle_shiny(opts)
                    if stop then return stop end
                    r = "shiny done"
                end
                if r == "cantrun" then goto next_round end
                if r == "stuck" then return "battle" end
                -- (species and level stay in wEnemyMon after the battle)
                if r ~= "shiny done" and opts.on_battle_over then opts.on_battle_over(State.read8(ENEMY_SPECIES), State.read8(ENEMY_LEVEL)) end
            end
        -- (a turn on the spot runs as a script too - not one to wait out:
        -- the move holds its way through it, State.real_script)
        elseif real_script() then
            if opts.script then opts.script() else sit_out_script() end
        else
            return nil
        end
        ::next_round::
    end
    return State.in_battle() and "battle" or nil
end
M.interruptions = interruptions
-- (data/recover.lua: a shiny nobody took over in the supervisor's wait -
-- run from it, the battle menu up)
M.run_from_wild = run_from_wild
M._handle_shiny = handle_shiny     -- (for the tests)

-- Turn to face a way without stepping: a one-frame tap from standing
-- turns (held any longer, the game may turn and then step).
function M.face(dir)
    for _ = 1, 4 do
        if State.facing() == dir then return true end
        joypad.set({[dir] = true}); emu.frameadvance()
        joypad.set({})
        frames(8)
    end
    return State.facing() == dir
end

-- One move of a plan. Returns "ok", "elsewhere" (moved, but not where the
-- plan said), "blocked" (didn't move), or "interrupted".
--
-- Walking on without a stop, like a player holding the pad: the game reads
-- the pad only between steps (on the frame after one ends - wX/YCoord
-- change as it ends) and ignores it mid-step. So once a step is under way
-- the walker already holds the NEXT move's way (a turn pressed a moment
-- early), and when it lands it's straight on to that move - no letting go,
-- no standing still on every tile. It stops only before a warp's fade or a
-- forced step, or at the end.
local CHAINS = {step = true, jump = true}   -- (a step across a map connection is a "step" too)
-- nextMv: the plan's next move (nil if this one leaves the map); more:
-- whether any walking follows at all (across an edge, the new map's plan).
local function do_move(mv, nextMv, more, onMoving)
    local before = State.where()
    waiting("a " .. tostring(mv.kind) .. " " .. tostring(mv.dir), mv)
    local warp = mv.kind == "warp" or mv.kind == "carpet"
    local chain = CHAINS[mv.kind] and more
    local ahead = chain and nextMv and nextMv.dir or nil
    -- Hold the way until the step starts (a first tap may only turn us).
    local tail = State.moving() and not State.stepping()
    Budget.hold = nil
    local held, started = 0, false
    while held < 40 do
        if State.in_battle() or real_script() then joypad.set({}); return "interrupted" end
        joypad.set({[mv.dir] = true})
        emu.frameadvance()
        held = held + 1
        local w = State.where()
        local moving = State.moving()
        if tail and not moving then tail = false end
        if State.stepping() or (moving and not tail) or w.map ~= before.map or w.x ~= before.x or w.y ~= before.y then started = true; break end
    end
    if not started then joypad.set({}); return "blocked" end
    -- Let the step (or jump, or warp - and the step out of the door after
    -- it, which the game takes for you) finish: on the planned tile (and,
    -- unless we walk straight on, standing still there), or still for a
    -- good while somewhere else.
    local n, still, committed = 0, 0, false
    local pushed = warp or mv.kind == "pushed"
    while n < (pushed and 400 or 120) do
        -- (the next way only once a real step is under way - held through
        -- a bump, it would step off from the wrong tile)
        committed = committed or State.stepping()
        -- The step is already committed. Give the hunt the unused part
        -- of this frame, before advancing, never on the landing frame.
        if committed and onMoving then onMoving() end
        if ahead and committed then joypad.set({[ahead] = true}) end
        emu.frameadvance()
        n = n + 1
        if State.in_battle() then return "interrupted" end
        -- (a phone call or someone stopping you as the step ends: not a
        -- bump - sit it out and go on, rather than walk round this tile)
        if not pushed and real_script() then joypad.set({}); return "interrupted" end
        local w = State.where()
        local arrived = w.map == mv.map and w.x == mv.x and w.y == mv.y
        if arrived and chain then
            -- (a frame the budget lets pass before the next pace keeps holding it)
            if ahead and emu.framecount then Budget.hold, Budget.holdFrame = ahead, emu.framecount() end
            break
        end
        local settled = not State.moving() and (not warp or w.map ~= before.map)
        still = settled and still + 1 or 0
        if arrived and still >= 3 then break end
        if not arrived and still >= (pushed and 90 or 20) then break end
    end
    M.stepsTaken = M.stepsTaken + (mv.kind == "jump" and 2 or 1)
    local w = State.where()
    if w.map == mv.map and w.x == mv.x and w.y == mv.y then return "ok" end
    if w.map == before.map and w.x == before.x and w.y == before.y then return "blocked" end
    return "elsewhere"
end

-- Fruit trees (data/berries.lua, M.berries - play sets it): only one right
-- beside a tile the walk steps on anyway - never a detour. Not in the Bug
-- Contest, not for a walk that says opts.noBerries.
M.berries = nil
local function berry_beside(mv, opts)
    local B = M.berries
    if not B or opts.noBerries or mv.kind == "warp" or mv.kind == "carpet" then return nil end
    local C = package.loaded["data.contest"]
    if C and C.running and C.running() then return nil end
    local ok, t = pcall(B.beside, mv.map, mv.x, mv.y)
    return ok and t or nil
end

-- A tree with fruit a little off this plan's way: the way to stand beside it instead, when going there and on
-- to the goal costs at most B.DETOUR steps more than the plan - else nil.
-- Only trees the plan passes within 3 tiles of are worked out (two plans
-- each: cheap - a few a walk at most). tried: trees already gone for this walk.
local function berry_detour(path, here, goal, routeOpts, opts, tried)
    local B = M.berries
    if not B or not B.pickable or opts.noBerries or goal.pacing or M.healing or #path == 0 then return nil end
    local C = package.loaded["data.contest"]
    if C and C.running and C.running() then return nil end
    local okT, byMap = pcall(B.trees_by_map)
    local list = okT and byMap[here.map]
    if not list then return nil end
    local now = os.time()
    for _, t in ipairs(list) do
        if not tried[t.n] then
            local near, beside = false, false
            for _, mv in ipairs(path) do
                if mv.map == here.map then
                    local d = math.abs(mv.x - t.x) + math.abs(mv.y - t.y)
                    if d == 1 then beside = true; break end
                    if d <= 3 then near = true end
                end
            end
            if near and not beside and B.pickable(t, now) then
                tried[t.n] = true
                local okA, toTree = pcall(World.route, here, {map = here.map, tiles = B.stands(t)}, routeOpts)
                local last = okA and toTree and toTree[#toTree]
                if last and last.map == here.map then
                    local from = {map = last.map, x = last.x, y = last.y, face = last.dir}
                    local okB, onward = pcall(World.route, from, goal, routeOpts)
                    if okB and onward and #toTree + #onward - #path <= (B.DETOUR or 4) then return toTree end
                end
            end
        end
    end
    return nil
end

-- Standing beside a tree with fruit (berry_beside said so before the step):
-- turn to it, A, its texts moved on, the count up by what the bag gained.
-- Nothing logged. A tree that gave
-- nothing is left for B.RETRY_SECONDS.
local function pick_berry(w)
    local B = M.berries
    joypad.set({}); Budget.hold = nil
    for _ = 1, 30 do if not State.moving() then break end; emu.frameadvance() end
    if State.in_battle() or real_script() then return false end
    local now = State.where()
    if now.map ~= w.map or now.x ~= w.x or now.y ~= w.y then return false end
    local okB, t, dir, id = pcall(B.beside, now.map, now.x, now.y)
    if not okB or not t then return false end
    if not M.face(dir) then return false end
    for _ = 1, 30 do if not State.script_running() then break end; emu.frameadvance() end
    local before = id and B.bag_count(id) or 0
    local started = false
    for _ = 1, 3 do
        if State.in_battle() then return false end
        press("A")
        for _ = 1, 30 do
            if real_script() then started = true; break end
            emu.frameadvance()
        end
        if started then break end
    end
    if started then sit_out_script(900) end
    local got = id and (B.bag_count(id) - before) or 0
    if got > 0 then
        pcall(B.add, got)
        return true
    end
    B.skip[t.n] = os.time() + (B.RETRY_SECONDS or 1800)
    return false
end
M._pick_berry = pick_berry      -- (for the tests)

-- The collision of the tile next to the player that way (wTile*), live.
local function tile_ahead(dir) return State.read8(TILE_DOWN + TILE_AT[dir]) end
local function cut_tree_ahead(dir) return (World.CUT_TREE or {})[tile_ahead(dir)] == true end

-- A "cut" move (world.lua, opts.cut): stand still, face the tree, and if
-- it's still there (the game's wTile* - it grows back on every map load,
-- battle and menu; a tree this walk cut and nothing has grown back is just
-- stepped onto) press A: "This tree can be CUT! Want to use CUT?" - YES
-- (M.screen's YES/NO helpers, else A once the box has sat there: YES is
-- picked already; never B, that's NO), the "used CUT!" text moved on with
-- A, the script waited out. The tile changed: the step, at once. Returns
-- do_move's results, or "nocut" (A's script ran M.CUT_TRIES times and the
-- tree is still there - this tree can't be cut), or "blocked" (A started
-- nothing at all, a few times: no word on the tree - planned round for a
-- few plans like any bump, not remembered).
local function do_cut(mv, nextMv, more)
    local step = {}
    for k, v in pairs(mv) do step[k] = v end
    step.kind = "step"
    for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
    if not M.face(mv.dir) then
        if State.in_battle() or real_script() then return "interrupted" end
        return "blocked"
    end
    -- (the turn runs as a little script of its own: over before A)
    for _ = 1, 30 do if not State.script_running() then break end; emu.frameadvance() end
    -- (ran: A started a script and the tree stayed - counts toward
    -- M.CUT_TRIES; an A that started nothing - lost while the screen
    -- faded back in after a battle - is just pressed again, a few times)
    local ran, lost = 0, 0
    while ran < M.CUT_TRIES and lost < 4 do
        if State.in_battle() or real_script() then return "interrupted" end
        if not cut_tree_ahead(mv.dir) then break end
        if ran + lost == 0 then log(string.format("Cutting the tree at %d,%d.", mv.x, mv.y)) end
        press("A")
        local n, idle, started = 0, 0, false
        while n < 1200 do
            if State.in_battle() then return "interrupted" end
            local running = State.script_running()
            if running then started = true end
            if not running and (started or n > 60) then break end
            if M.screen and M.screen.yes_no_waiting() then
                M.screen.answer(true, press); idle = 0; n = n + 10
            elseif ButtonWait.advance_text and ButtonWait.advance_text(M.screen) then
                idle, n = 0, n + 1
            elseif ButtonWait.waiting() then
                press("A"); idle = 0; n = n + 5
            else
                emu.frameadvance(); n = n + 1; idle = idle + 1
                -- (no screen helpers: the YES/NO box takes no ButtonWait -
                -- A once it has sat a moment, YES being the default; with
                -- them, the same after 2 s in case they don't see the box)
                if running and idle >= (M.screen and 120 or 40) then press("A"); idle = 0 end
            end
        end
        frames(4)
        if not cut_tree_ahead(mv.dir) then break end
        if started then ran = ran + 1 else lost = lost + 1 end
        log(string.format("(The tree at %d,%d is still there after A%s.)", mv.x, mv.y, started and "" or " - nothing happened"))
    end
    if cut_tree_ahead(mv.dir) then return ran >= M.CUT_TRIES and "nocut" or "blocked" end
    return do_move(step, nextMv, more)
end

-- A "surf" move (world.lua, opts.surf): from land onto the water ahead.
-- Stand still, face it, A: "The water is calm. Want to SURF?" - YES (as for
-- Cut), the "used SURF!" text moved on with A; the game then hops onto the
-- water by itself. Already surfing (a plan made on land, a battle since):
-- just the step. Returns "ok" on the water tile, "interrupted", or
-- "blocked" (A started nothing, a few times).
local function do_surf(mv, nextMv, more)
    local step = {}
    for k, v in pairs(mv) do step[k] = v end
    step.kind = "step"
    for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
    if State.surfing() then return do_move(step, nextMv, more) end
    if not M.face(mv.dir) then
        if State.in_battle() or real_script() then return "interrupted" end
        return "blocked"
    end
    for _ = 1, 30 do if not State.script_running() then break end; emu.frameadvance() end
    for try = 1, 4 do
        if State.in_battle() or real_script() then return "interrupted" end
        if try == 1 then log(string.format("Surfing at %d,%d.", mv.x, mv.y)) end
        press("A")
        local n, idle, started = 0, 0, false
        while n < 1200 do
            if State.in_battle() then return "interrupted" end
            local running = State.script_running()
            if running then started = true end
            if not running and (started or n > 60) then break end
            if M.screen and M.screen.yes_no_waiting() then
                M.screen.answer(true, press); idle = 0; n = n + 10
            elseif ButtonWait.advance_text and ButtonWait.advance_text(M.screen) then
                idle, n = 0, n + 1
            elseif ButtonWait.waiting() then
                press("A"); idle = 0; n = n + 5
            else
                emu.frameadvance(); n = n + 1; idle = idle + 1
                if running and idle >= (M.screen and 120 or 40) then press("A"); idle = 0 end
            end
        end
        -- (the hop onto the water is a movement of its own: done once the
        -- player stands still again)
        for _ = 1, 90 do if not State.moving() and not State.script_running() then break end; emu.frameadvance() end
        frames(4)
        if State.surfing() then
            local w = State.where()
            if w.x == mv.x and w.y == mv.y then return "ok" end
            return "elsewhere"
        end
        log(string.format("(Not surfing after A at %d,%d%s.)", mv.x, mv.y, started and "" or " - nothing happened"))
    end
    return "blocked"
end

-- A "whirl" move (world.lua, opts.whirl - section 8): surfing, a whirlpool
-- ahead. Face it, A: "A whirlpool is in / the way." "Want to use /
-- WHIRLPOOL?" - YES, "used WHIRLPOOL!" - the tile turns to water (till the
-- map loads again); then the step onto it.
local function do_whirl(mv, nextMv, more)
    local step = {}
    for k, v in pairs(mv) do step[k] = v end
    step.kind = "step"
    for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
    if not M.face(mv.dir) then
        if State.in_battle() or real_script() then return "interrupted" end
        return "blocked"
    end
    for _ = 1, 30 do if not State.script_running() then break end; emu.frameadvance() end
    for try = 1, 3 do
        if State.in_battle() or real_script() then return "interrupted" end
        if not (World.WHIRLPOOL or {})[tile_ahead(mv.dir)] then break end
        if try == 1 then log(string.format("Whirlpool at %d,%d.", mv.x, mv.y)) end
        press("A")
        local n, idle, started = 0, 0, false
        while n < 1200 do
            if State.in_battle() then return "interrupted" end
            local running = State.script_running()
            if running then started = true end
            if not running and (started or n > 60) then break end
            if M.screen and M.screen.yes_no_waiting() then
                M.screen.answer(true, press); idle = 0; n = n + 10
            elseif ButtonWait.advance_text and ButtonWait.advance_text(M.screen) then
                idle, n = 0, n + 1
            elseif ButtonWait.waiting() then
                press("A"); idle = 0; n = n + 5
            else
                emu.frameadvance(); n = n + 1; idle = idle + 1
                if running and idle >= (M.screen and 120 or 40) then press("A"); idle = 0 end
            end
        end
        frames(4)
    end
    if (World.WHIRLPOOL or {})[tile_ahead(mv.dir)] then return "blocked" end
    return do_move(step, nextMv, more)
end

-- A "climb" move (world.lua, opts.falls - the League section): surfing below
-- a waterfall, facing up. A: "It's a big waterfall." "Do you want to use /
-- WATERFALL?" - YES, "used WATERFALL!"; the game carries the player up till
-- the tile isn't a waterfall (Script_UsedWaterfall). "ok" at the top.
local function do_climb(mv, nextMv, more)
    for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
    if not M.face(mv.dir) then
        if State.in_battle() or real_script() then return "interrupted" end
        return "blocked"
    end
    for _ = 1, 30 do if not State.script_running() then break end; emu.frameadvance() end
    for try = 1, 3 do
        if State.in_battle() or real_script() then return "interrupted" end
        if try == 1 then log(string.format("Waterfall up to %d,%d.", mv.x, mv.y)) end
        press("A")
        local n, idle, started = 0, 0, false
        while n < 1800 do
            if State.in_battle() then return "interrupted" end
            local running = State.script_running() or State.moving()
            if running then started = true end
            if not running and (started or n > 60) then break end
            if M.screen and M.screen.yes_no_waiting() then
                M.screen.answer(true, press); idle = 0; n = n + 10
            elseif ButtonWait.advance_text and ButtonWait.advance_text(M.screen) then
                idle, n = 0, n + 1
            elseif ButtonWait.waiting() then
                press("A"); idle = 0; n = n + 5
            else
                emu.frameadvance(); n = n + 1; idle = idle + 1
                if running and idle >= (M.screen and 120 or 40) then press("A"); idle = 0 end
            end
        end
        for _ = 1, 90 do if not State.moving() and not State.script_running() then break end; emu.frameadvance() end
        frames(4)
        local w = State.where()
        if w.map == mv.map and w.x == mv.x and w.y == mv.y then return "ok" end
        log(string.format("(Still below the waterfall after A, at %d,%d%s.)", w.x, w.y, started and "" or " - nothing happened"))
    end
    return "blocked"
end
M._do_climb = do_climb

-- A "slide" move (world.lua: ice ahead). Held till the player moves (a tap
-- facing another way only turns), then wait till the slide has stopped.
-- "ok" where the plan said, "elsewhere" somewhere else on the map,
-- "interrupted" for a battle or a script.
local function do_slide(mv, nextMv, more)
    for _ = 1, 60 do if not State.moving() then break end; emu.frameadvance() end
    for f = 1, 24 do
        joypad.set({[mv.dir] = true}); emu.frameadvance()
        if f >= 3 and State.moving() then break end
    end
    local still = 0
    for _ = 1, 600 do
        emu.frameadvance()
        if State.in_battle() or real_script() then return "interrupted" end
        if not State.moving() then still = still + 1 else still = 0 end
        if still >= 8 then break end
    end
    local w = State.where()
    if w.map == mv.map and w.x == mv.x and w.y == mv.y then return "ok" end
    return "elsewhere"
end
M._do_slide = do_slide

local function at_goal(goal, w)
    if w.map ~= goal.map then return false end
    for _, t in ipairs(goal.tiles or {{goal.x, goal.y, goal.face}}) do
        if t[1] == w.x and t[2] == w.y then return true, t[3] end
    end
    return false
end

-- ------------------------------------------------------------ healing

-- The Pokemon Center cheapest to walk to from start ({map, x, y, face}),
-- of the four fewest maps away: {key, nurse = {x, y}, steps, cost}, or nil.
-- skip[key]: leave that one out.
function M.nearest_center(start, flag, skip)
    local dist, centers = World.map_distances(start.map), {}
    for key, m in pairs(World.data.maps) do
        if m.name:match("Pokecenter1F$") and dist[key] and not (skip and skip[key]) then centers[#centers + 1] = key end
    end
    table.sort(centers, function(a, b) return dist[a] < dist[b] end)
    local best
    -- (slack 1 first - quick; none found that way: any maps. The way out of
    -- Lugia's chamber loops through the Whirl Islands' Cave, off the
    -- shortest chain of maps: "no Pokemon Center to walk to", the
    -- stock-take run, 2026-12-08)
    for _, slack in ipairs({1, false}) do
        for i = 1, math.min(4, #centers) do
            local key = centers[i]
            for _, o in ipairs(World.data.maps[key].objs) do
                if o[3] == "NURSE" then
                    local spots = World.talk_spots(key, o[1], o[2])
                    -- (M.uncuttable's trees walls here too: the walk there goes round them)
                    local path, cost = World.route(start, {map = key, tiles = spots}, {flag = flag, slack = slack or nil, limit = 60000, block = M.route_block()})
                    if path and (not best or cost < best.cost) then best = {key = key, nurse = {o[1], o[2]}, cost = cost, steps = #path} end
                end
            end
        end
        if best then break end
    end
    return best
end

-- Center `key` ({key, nurse, cost, steps} as nearest_center), or nil.
function M.center_info(start, key, flag)
    local best
    for _, o in ipairs(World.data.maps[key].objs) do
        if o[3] == "NURSE" then
            local spots = World.talk_spots(key, o[1], o[2])
            local path, cost = World.route(start, {map = key, tiles = spots}, {flag = flag, slack = 1, limit = 20000, block = M.route_block()})
            -- (no way near the shortest chain of maps: any maps - nearest_center)
            if not path then path, cost = World.route(start, {map = key, tiles = spots}, {flag = flag, limit = 60000, block = M.route_block()}) end
            if path and (not best or cost < best.cost) then best = {key = key, nurse = {o[1], o[2]}, cost = cost, steps = #path} end
        end
    end
    return best
end

-- The doors on a map that lead into a Pokemon Center: {{x, y, centerKey}}.
local doorsOf = {}
function M.center_doors(map)
    local d = doorsOf[map]
    if d then return d end
    d = {}
    local m = World.data.maps[map]
    for _, w in ipairs(m and m.warps or {}) do
        local t = World.data.maps[w[3]]
        if t and t.name:match("Pokecenter1F$") then d[#d + 1] = {w[1], w[2], w[3]} end
    end
    doorsOf[map] = d
    return d
end

-- The Center whose door is within M.TOPUP_DOOR steps of (map, x, y), or nil.
function M.center_door_near(map, x, y)
    for _, d in ipairs(M.center_doors(map)) do
        if math.abs(d[1] - x) + math.abs(d[2] - y) <= M.TOPUP_DOOR then return d[3] end
    end
    return nil
end

-- Worth popping in for PP (the lead under M.TOPUP_LEAD, anyone else under
-- M.TOPUP_OTHERS; a fresh catch riding along doesn't count): why, or nil.
function M.topup_why()
    if not (M.fighter and M.fighter.party_mons and M.fighter.pp_share) then return nil end
    local mons = M.fighter.party_mons()
    local riding = M.passengers and M.passengers() or {}
    local leadSeen = false
    for k, m in ipairs(mons) do
        if not m.egg and not riding[k] then
            local name = M.fighter.species_name(m.species)
            if m.hp <= 0 then return string.format("%s has fainted", name) end
            local limit = leadSeen and M.TOPUP_OTHERS or M.TOPUP_LEAD
            local front = leadSeen and "" or ", out in front,"
            if m.maxhp and m.maxhp > 0 and m.hp < limit * m.maxhp then
                return string.format("%s%s is down to %d%% HP", name, front, math.floor(m.hp * 100 / m.maxhp + 0.5))
            end
            local share = M.fighter.pp_share(m)
            if share and share < limit then
                return string.format("%s%s is down to %d%% of its PP", name, front, math.floor(share * 100 + 0.5))
            end
            leadSeen = true
        end
    end
    return nil
end

function M.center_name(key)
    local n = World.map(key).name:gsub("Pokecenter1F$", "")
    return n .. " Pokemon Center"
end

-- Standing at the counter facing the nurse: talk, A at the text, YES (the
-- default) at "Shall we heal...?", through the healing and the goodbye,
-- until her script is over.
M.NURSE_TRIES = 3
function M.talk_to_nurse()
    for _ = 1, M.NURSE_TRIES do
        press("A")
        local n, idle, started = 0, 0, false
        while n < 1800 do
            local running = State.script_running()
            if running then started = true end
            if not running and n > 30 then break end
            if ButtonWait.advance_text and ButtonWait.advance_text(M.screen) then
                idle, n = 0, n + 1
            elseif ButtonWait.waiting() then
                press("A"); idle = 0; n = n + 5
            else
                emu.frameadvance(); n = n + 1; idle = idle + 1
                if idle >= 40 then press("A"); idle = 0 end   -- the YES/NO box: YES is already picked
            end
        end
        if started then break end
        frames(20)
    end
    frames(20)
    local hp = State.party_hp()
    return hp ~= nil and hp >= 0.999
end

local SERIOUS = {shiny = true, whiteout = true, data = true, battle = true, trainer = true}

-- The town's shop ({key, name, clerks}): data/mart.lua's shop_of (Goldenrod:
-- the Dept Store's 2F, two clerks); a mart without it - "<town>Mart" and its
-- one clerk, as before.
local function shop_of(town)
    if M.mart.shop_of then return M.mart.shop_of(town, World) end
    local mk = World.key_of(town .. "Mart")
    if not mk then return nil end
    for _, o in ipairs(World.map(mk).objs) do
        if o[3] == "CLERK" then return {key = mk, name = town .. " Mart", clerks = {{o[1], o[2]}}} end
    end
    return nil
end

-- After a heal: the Mart in the same town, if there is one and the bag
-- wants something (data/mart.lua's rules). nil, or why the walk must stop.
-- Goldenrod's Dept Store: the potions clerk, then the ball clerk - each
-- buy() plans from what that clerk sells (wCurMartItems), and the second one
-- knows the first bought stock (any number of balls, as at one Mart).
local function shop_after(c, opts, say)
    if not M.mart then return nil end
    local town = World.map(c.key).name:gsub("Pokecenter1F$", "")
    local shop = shop_of(town)
    if not shop or #shop.clerks == 0 then return nil end
    local want = M.mart.wants()
    if not want then return nil end
    local clerks = M.mart.clerks_for and M.mart.clerks_for(shop, want) or {shop.clerks[1]}
    say(string.format("Shopping at the %s: %s.", shop.name, M.mart.describe(want)))
    M.healing = true
    local bought, stop = false, nil
    for i, clerk in ipairs(clerks) do
        local ok, why = M.go_talk(shop.key, clerk[1], clerk[2], opts)
        if ok then
            local o = {say = say}
            if i > 1 and M.mart.plan then
                o.plan = function(have, money, sells) return M.mart.plan(have, money, sells, nil, {stockBought = bought}) end
            end
            local got = M.mart.buy(o)
            if type(got) == "table" and #got > 0 then bought = true end
        else
            if SERIOUS[why] then stop = why
            else say(string.format("(Couldn't get to the %s: %s - walking on.)", shop.name, tostring(why))) end
            break
        end
    end
    M.healing = false
    return stop
end
M._shop_after = shop_after     -- (for the tests)

-- Walk to Center c, heal (and shop), and return nil (go on) or why the
-- walk must stop.
local plan_visit        -- (below, with the other plans made ahead)
local function heal_at(c, hpState, opts, say)
    if opts and opts.done then
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.done = nil
        opts = o
    end
    M.healing = true
    -- (the Mart, the PC and the way on after them: planned while it walks
    -- there and the nurse talks - never worked out standing at a counter)
    -- (hpState.walkGoal: the walk this visit interrupts - M.go's - goes on
    -- from the Center afterwards: that way too)
    if plan_visit then
        local okV, errV = pcall(plan_visit, c, opts or {}, hpState and hpState.walkGoal)
        if not okV then log("(Planning the Center visit ahead: " .. tostring(errV) .. ")") end
    end
    local ok, why = M.go_talk(c.key, c.nurse[1], c.nurse[2], opts)
    local healed = ok and M.talk_to_nurse()
    if ok and not healed then
        ok, why = M.go_talk(c.key, c.nurse[1], c.nurse[2], opts)
        healed = ok and M.talk_to_nurse()
    end
    M.healing = false
    if not ok then
        -- (it never got there: what was planned from the Center is no use
        -- now - and must not be finished on the spot by the next walk)
        local warm = package.loaded["data.warmup"]
        if type(warm) == "table" and warm.drop_all then pcall(warm.drop_all, "visit: ") end
    end
    if ok then
        say(healed and "Healed at the counter." or "Talked to the nurse, but the party isn't at full HP.")
        if not healed then hpState.skip = hpState.skip or {}; hpState.skip[c.key] = true end
        -- (before the Mart: a caught Pokemon's item taken and the Pokemon
        -- released - play's item_jobs - so the Mart sells it this visit;
        -- review, 2026-11-14)
        if M.before_shop then
            -- (in the Center still: no balls / box check of its own walk to
            -- the PC - the trip it would start is this one; review, 2026-11-16)
            local wasSupplying = M._supplying
            M._supplying = true
            local okB, errB = pcall(M.before_shop, c.key, opts)
            M._supplying = wasSupplying
            if not okB then say("(Before the Mart: " .. tostring(errB) .. ")") end
        end
        local stop = shop_after(c, opts, say)
        if stop then return stop end
        if M.teamer then
            M.healing = true
            stop = M.teamer.manage(c.key, opts)
            M.healing = false
            if stop then return stop end
        end
        return nil
    end
    if SERIOUS[why] then return why end
    say(string.format("(Couldn't get to the %s: %s - walking on.)", M.center_name(c.key), tostring(why)))
    hpState.skip = hpState.skip or {}
    hpState.skip[c.key] = true
    return nil
end
M.heal_at = heal_at       -- (data/joey.lua: a trip to buy balls)

-- Every party member but the lead (index i) that isn't fainted or an egg has
-- at least M.HEALTHY of its HP - and there's at least one.
function M.others_healthy(party, i)
    local n = 0
    for k, m in ipairs(party) do
        if k ~= i and not m.egg and m.hp > 0 then
            if m.hp < M.HEALTHY * m.maxhp then return false end
            n = n + 1
        end
    end
    return n > 0
end

-- After each battle (every plan, in fact): is the lead under M.LOW_HP, or
-- anyone poisoned (asleep, burned...)? Then, in this order:
--   * before the first badge: the nearest Center, wherever we are;
--   * in a cave with the others healthy: a low lead fights on (a status
--     still counts);
--   * a Center within M.CENTER_NEAR steps: go there - it heals both. A
--     poisoned one that wouldn't make it (1 HP every 4 steps) gets its
--     Antidote first;
--   * no Center in reach: the bag - cures, potions;
--   * still low or still poisoned: the nearest Center, however far.
-- nil to go on, or why the walk must stop.
-- Whether the wild one in battle is one to catch though not shiny:
-- opts.catch_species[species] is true, or a function of its level (the
-- hunt's missing catcher: only levels that would do the job).
-- Or M.extra_catch(species, level) says so, on any walk that may catch
-- (opts.catch): the testing switch - set by play - a regular one still
-- needed is caught wherever it's met, the way a real shiny would be on a
-- training trip or a walk to Joey.
M.extra_catch = nil
function M.wanted_catch(opts)
    local sp, lv = State.read8(ENEMY_SPECIES), State.read8(ENEMY_LEVEL)
    local w = opts.catch_species and opts.catch_species[sp]
    if type(w) == "function" then w = w(lv) end
    if w then return true end
    if opts.catch and M.extra_catch then
        local ok, yes = pcall(M.extra_catch, sp, lv)
        return (ok and yes) and true or false
    end
    return false
end

-- Held-item catches: a regular wild one caught only for what it holds, when
-- M.item_catch(species, item, level) -> true, why (set by play -
-- data/item_farm.lua's decide; why: "a Big Mushroom (sells for $2500)").
-- Only on walks that may catch (opts.catch) and with a fighter to catch it -
-- the catcher's regular routine. Caught: M.on_item_catch(species, item,
-- level) - play queues the TAKE and the release at the next Center's PC.
M.item_catch = nil
M.on_item_catch = nil
-- The wild one in battle is one to catch for its item: its item id and why, or nil.
function M.item_wanted(opts)
    if not (opts.catch and M.fighter and M.item_catch) then return nil end
    local item = State.read8(ENEMY_ITEM)
    if item == 0 then return nil end
    local ok, yes, why = pcall(M.item_catch, State.read8(ENEMY_SPECIES), item, State.read8(ENEMY_LEVEL))
    if ok and yes then return item, why end
    return nil
end

local function look_after_party(hpState, opts, say, flag)
    -- (not while a story script runs - no Start menu then: after Lance it
    -- tried a Parlyz Heal twice in his cutscene, 2026-12-06)
    if real_script() then return nil end
    local party = M.bag.party()
    local i = M.bag.lead(party)
    if not i then return nil end
    local m = party[i]
    local low = m.maxhp > 0 and m.hp < M.LOW_HP * m.maxhp
    local sick, poisoned, sig = {}, {}, ""
    local riding = M.passengers and M.passengers() or {}
    -- (from the party as it is now - again after anything that can change it:
    -- a Center visit's PC jobs took a 6-party to 4 and an old list's slot 5
    -- was read - "attempt to index a nil value"; the replay test, 2026-11-16)
    local function find_sick()
        sick, poisoned, sig = {}, {}, ""
        for k, p in ipairs(party) do
            if not p.egg and p.hp > 0 and p.status ~= 0 and not riding[k] then
                sick[#sick + 1] = k
                sig = sig .. k .. ":" .. p.status .. " "
                if p.status & 0x08 ~= 0 then poisoned[k] = p end
            end
        end
    end
    find_sick()
    -- (hunting: a sleep move that isn't full either - but a chat vote for
    -- another spot or lead goes first: the trip's training at the Center
    -- called the vote off, the replay test, 2026-12-22)
    local topUp = opts and opts.hunting and not (M.vote_waits and M.vote_waits())
    local ppWhy, nearOnly = nil, false
    if M.fighter and M.fighter.pp_trouble then ppWhy, nearOnly = M.fighter.pp_trouble(topUp) end
    if ppWhy and M.ppHealed and M.ppHealed.why == ppWhy and os.time() - M.ppHealed.at < M.PP_RETRY_SECONDS then
        if not M.ppHealed.said then
            M.ppHealed.said = true
            say(string.format("(%s - even right after a Center: a Center can't fix that, going on.)", ppWhy:gsub("^%l", string.upper)))
        end
        ppWhy = nil
        hpState.ppTried = nil
    end
    if ppWhy and hpState.ppTried ~= ppWhy then
        hpState.ppTried = ppWhy
        local w0 = State.where()
        local c0 = M.nearest_center({map = w0.map, x = w0.x, y = w0.y, face = State.facing()}, flag, hpState.skip)
        -- (half PP: only a Center nearby; out of attacks: however far)
        if c0 and nearOnly and c0.steps > M.CENTER_NEAR then c0 = nil end
        if c0 then
            say(string.format("%s - the %s refills it (%d steps).", ppWhy:gsub("^%l", string.upper), M.center_name(c0.key), c0.steps))
            local stop = heal_at(c0, hpState, opts, say)
            if stop then return stop end
            -- (only when the heal didn't fix it - the same trouble straight
            -- after it; PP spent again in the fights after is a new trip: a
            -- Bellsprout's 10 Vine Whips gone in 43 seconds - the log,
            -- 2026-11-14 - was taken for a Center that can't help)
            local still = M.fighter.pp_trouble(topUp) == ppWhy
            M.ppHealed = still and {why = ppWhy, at = os.time()} or nil
            party = M.bag.party()
            i = M.bag.lead(party)
            if not i then return nil end
            m = party[i]
            low = m.maxhp > 0 and m.hp < M.LOW_HP * m.maxhp
        end
    elseif not ppWhy then
        hpState.ppTried = nil
    end
    local down = {}
    for _, p in ipairs(party) do
        if not p.egg and p.maxhp > 0 and p.hp == 0 then down[#down + 1] = M.bag.name_of(p.species) end
    end
    local coreFit = 0
    if #down > 0 then
        local core = M.core_slots and M.core_slots(party) or nil
        for k, p in ipairs(party) do
            if not p.egg and (core == nil or core[k]) and p.maxhp > 0 and p.hp > M.CORE_HP * p.maxhp then coreFit = coreFit + 1 end
        end
    end
    local traineeDown = nil
    if #down > 0 and type(opts.trainee) == "string" and M.fighter and M.fighter.party_mons then
        local okM, mons = pcall(M.fighter.party_mons)
        for _, p in ipairs(okM and mons or {}) do
            if not p.egg and p.fp == opts.trainee and p.maxhp > 0 and p.hp == 0 then traineeDown = M.bag.name_of(p.species) end
        end
    end
    if #down > 0 and (coreFit < M.CORE_NEEDED or traineeDown) then
        local fstate = "fainted:" .. table.concat(down, ",")
        if hpState.said ~= fstate then
            local w = State.where()
            local c = M.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, flag, hpState.skip)
            if c then
                hpState.said = fstate
                if traineeDown and coreFit >= M.CORE_NEEDED then
                    say(string.format("%s, the one in training, fainted - it gets no EXP like that: the %s is %d steps away, going to heal there.",
                        traineeDown, M.center_name(c.key), c.steps))
                else
                say(string.format("%s fainted and only %d of the team's core %s over %d%% HP - the %s is %d steps away: going to heal there.",
                    table.concat(down, " and "), coreFit, coreFit == 1 and "is" or "are", math.floor(M.CORE_HP * 100 + 0.5), M.center_name(c.key), c.steps))
                end
                local stop = heal_at(c, hpState, opts, say)
                if stop then return stop end
                party = M.bag.party()
                i = M.bag.lead(party)
                if not i then return nil end
                m = party[i]
                low = m.maxhp > 0 and m.hp < M.LOW_HP * m.maxhp
                sick, poisoned, sig = {}, {}, ""
                for k, p in ipairs(party) do
                    if not p.egg and p.hp > 0 and p.status ~= 0 then
                        sick[#sick + 1] = k
                        sig = sig .. k .. ":" .. p.status .. " "
                        if p.status & 0x08 ~= 0 then poisoned[k] = p end
                    end
                end
            end
        end
    end
    -- (the switch-training partner low)
    local pk = opts.trainee and M.partner_slot and M.partner_slot() or nil
    local pm = pk and pk ~= i and party[pk] or nil
    if pm and not pm.egg and pm.hp > 0 and pm.maxhp > 0 and pm.hp < M.LOW_HP * pm.maxhp then
        local pstate = "partner:" .. pk .. ":" .. pm.hp
        if hpState.said ~= pstate then
            hpState.said = pstate
            local pw = State.where()
            local pc = M.nearest_center({map = pw.map, x = pw.x, y = pw.y, face = State.facing()}, flag, hpState.skip)
            local pwho = string.format("%s, who comes in to finish the training fights, is down to %d%% HP", M.bag.name_of(pm.species), math.floor(100 * pm.hp / pm.maxhp))
            if pc and ((M.CENTER_BEFORE_BADGE and State.badges() == 0) or pc.steps <= M.CENTER_NEAR) then
                say(string.format("%s - the %s is %d steps away: going to heal there.", pwho, M.center_name(pc.key), pc.steps))
                local stop = heal_at(pc, hpState, opts, say)
                if stop then return stop end
            elseif M.bag.has_heals() then
                say(pwho .. " - using a potion.")
                M.bag.heal_lead(0.8, {say = say, slot = pk})
            elseif pc then
                say(string.format("%s and no potions - walking to the %s (%d steps).", pwho, M.center_name(pc.key), pc.steps))
                local stop = heal_at(pc, hpState, opts, say)
                if stop then return stop end
            end
            party = M.bag.party()
            i = M.bag.lead(party)
            if not i then return nil end
            m = party[i]
            low = m.maxhp > 0 and m.hp < M.LOW_HP * m.maxhp
        end
    end
    if not low then M._caveSaid = nil end      -- (said again only after it was back up)
    if not low and #sick == 0 then hpState.said = nil; return nil end
    -- (the healer first: free, here and now - a Center only if it can't)
    if low and M.field_heal and (M.field_heal(1, {say = say}) or 0) > 0 then
        party = M.bag.party()
        i = M.bag.lead(party)
        if not i then return nil end
        m = party[i]
        low = m.maxhp > 0 and m.hp < M.LOW_HP * m.maxhp
        if not low then say(M.bag.name_of(m.species) .. " is topped up by the team's healer - no Center needed.") end
        if not low and #sick == 0 then hpState.said = nil; return nil end
    end
    party = M.bag.party()
    i = M.bag.lead(party)
    if not i then return nil end
    m = party[i]
    low = low and m.maxhp > 0 and m.hp < M.LOW_HP * m.maxhp
    find_sick()
    if not low and #sick == 0 then hpState.said = nil; return nil end
    local state = (low and ("low" .. i) or "") .. "|" .. sig
    if hpState.said == "done:" .. state then return nil end    -- (did all there is, nothing's changed)
    local w = State.where()
    local always = M.CENTER_BEFORE_BADGE and State.badges() == 0
    local env = World.map(w.map) and World.map(w.map).env
    local what = {}
    if low then what[1] = string.format("%s is down to %d%% HP", M.bag.name_of(m.species), math.floor(100 * m.hp / m.maxhp)) end
    for _, k in ipairs(sick) do
        if party[k] then what[#what + 1] = string.format("%s is %s", M.bag.name_of(party[k].species), M.bag.status_name(party[k].status)) end
    end
    local traineeLead = false
    if low and opts.trainee then
        if opts.trainee == true then traineeLead = true
        elseif M.fighter and M.fighter.party_mons then
            local okM, mons = pcall(M.fighter.party_mons)
            traineeLead = okM and mons and mons[i] ~= nil and mons[i].fp == opts.trainee or false
        end
    end
    if low and not always and not traineeLead and (env == "CAVE" or env == "DUNGEON") and M.others_healthy(party, i) then
        local caveKey = i .. ":" .. tostring(m.species)
        if M._caveSaid ~= caveKey then
            say(what[1] .. ", but we're in a cave and the others are healthy - fighting on.")
            M._caveSaid = caveKey
        end
        low = false
        table.remove(what, 1)
        if #sick == 0 then return nil end
    end
    local who = table.concat(what, ", ")
    local here = {map = w.map, x = w.x, y = w.y, face = State.facing()}
    local c = M.nearest_center(here, flag, hpState.skip)
    if c and (always or c.steps <= M.CENTER_NEAR) then
        -- (poison costs 1 HP every 4 steps out here - one that wouldn't
        -- make it gets its cure now)
        local danger, any = {}, false
        for k, p in pairs(poisoned) do
            if p.hp * 4 <= c.steps + 8 and not (M.spare_slot and M.spare_slot(k)) then danger[k] = true; any = true end
        end
        if any then M.bag.cure_party({say = say, only = danger}) end
        say(string.format("%s - the %s is %d steps away: going to heal there.", who, M.center_name(c.key), c.steps))
        return heal_at(c, hpState, opts, say)
    end
    -- No Center in reach: the bag.
    local far = c and string.format(" (the nearest Center is %d steps)", c.steps) or ""
    if #sick > 0 then
        say(who .. far .. " - using the bag.")
        M.bag.cure_party({say = say})
    end
    if low and M.bag.has_heals() then
        if #sick == 0 then say(who .. far .. " - using a potion.") end
        local _, ok = M.bag.heal_lead(M.LOW_HP, {say = say})
        if ok then low = false end
    end
    local stillPoisoned = false
    for _, p in ipairs(M.bag.party()) do
        if not p.egg and p.hp > 0 and p.status & 0x08 ~= 0 then stillPoisoned = true end
    end
    if (low or stillPoisoned) and c then
        say(string.format("%s - walking to the %s (%d steps).", low and "Still low and no potions left" or "Still poisoned, no Antidote",
            M.center_name(c.key), c.steps))
        return heal_at(c, hpState, opts, say)
    end
    if low or stillPoisoned then say("No Pokemon Center I can walk to - going on.") end
    -- (all done that can be: not again until something changes)
    party = M.bag.party()
    i = M.bag.lead(party)
    local after = ""
    for k, p in ipairs(party) do
        if not p.egg and p.hp > 0 and p.status ~= 0 then after = after .. k .. ":" .. p.status .. " " end
    end
    local lowNow = i and party[i].hp < M.LOW_HP * party[i].maxhp
    hpState.said = "done:" .. ((lowNow and ("low" .. i)) or "") .. "|" .. after
    return nil
end

-- Walk to goal: {map, x, y, face} or {map, tiles = {{x, y, face}, ...}}.
-- opts: flags (world_data.flags, for which people are shown / trainers
-- beaten - read live), surf, cut (true/false: through Cut trees or not;
-- nil: M.can_cut), trainers (walk through their sight),
-- on_battle_over(species, level) after running from a wild one,
-- on_map(key) on arriving in each map (after its data check), say(text)
-- for the log/overlay, max_plans.
-- opts.fight_wild: fight wild battles too (testing the fighter) - a shiny
-- still stops it. on_fight_over(wasTrainer) after a battle fought and won.
-- opts.bike: true - on the Bicycle whatever the length (the hunt); false -
-- on foot; nil - M.BIKE_STEPS+ steps (M.bike).
-- Returns true, or false and why ("shiny", "trainer", "whiteout", "battle", "data",
-- "no route: ...", "stuck").
-- Whether this walk may pop into a Center it passes for PP: not on the way
-- to (or inside) a Center or Mart already, not when the caller says no.
local function topup_ok(goal, opts)
    if not M.bag or M.healing or opts.noTopUp then return false end
    local g = goal.map and World.data.maps[goal.map]
    if g and g.name:match("Pokecenter") then return false end
    return true
end

-- The extra walls for World.route's opts.block ({[map] = {["x,y"] = true}}):
-- this walk's scene triggers that sent us back, and every Cut tree in
-- M.uncuttable. A fresh table - neither is changed.
function M.route_block(sceneBlock)
    local b = {}
    for map, tiles in pairs(sceneBlock or {}) do
        b[map] = {}
        for k in pairs(tiles) do b[map][k] = true end
    end
    for mk in pairs(M.uncuttable) do
        local map, xy = mk:match("^(%S+) (%S+)$")
        if map then
            b[map] = b[map] or {}
            b[map][xy] = true
        end
    end
    return b
end

-- How much of a path the bike takes: its steps (a ledge jump 2) until the
-- first move into a map that puts you off it (M.bike.keeps false).
function M.bike_steps(path)
    local n = 0
    for _, mv in ipairs(path or {}) do
        if not (M.bike and M.bike.keeps(mv.map)) then break end
        n = n + (mv.kind == "jump" and 2 or 1)
    end
    return n
end

-- Before following a plan: on (or off) the bike as M.bike's rules say.
-- nil: nothing pressed - follow the plan; "on" / "off" / "failed": the
-- Pack was open - plan again from where we are. bs: this walk's tries.
local function bike_before(path, w, opts, say, bs)
    local B = M.bike
    if not B then return nil end
    local okR, riding = pcall(B.riding)
    if not okR then return nil end
    if opts.bike == false then
        if not riding or bs.offTried then return nil end
        bs.offTried = true
        local ok, done, why = pcall(B.off, {say = say, why = "this walk is on foot"})
        if not (ok and done) then say("(Couldn't get off the Bicycle: " .. tostring(ok and why or done) .. " - riding on.)") end
        return "off"
    end
    if riding or bs.failed then return nil end
    if M.bikeFailedAt and os.time() - M.bikeFailedAt < M.BIKE_RETRY_SECONDS then return nil end
    if State.surfing() or not B.owned() or not B.allowed(w.map) then return nil end
    local steps = M.bike_steps(path)
    if steps == 0 or (opts.bike ~= true and steps < M.BIKE_STEPS) then return nil end
    local ok, done, why = pcall(B.on, {say = say, why = opts.bike == true and "hunting" or (steps .. " steps")})
    if ok and done then
        M.bikeFailedAt = nil
        if M.after_bike_on then
            local okH, errH = pcall(M.after_bike_on, opts)
            if not okH then say("(After getting on the Bicycle: " .. tostring(errH) .. ")") end
        end
        return "on"
    end
    bs.failed, M.bikeFailedAt = true, os.time()
    say("(Not on the Bicycle: " .. tostring(ok and why or done) .. " - walking.)")
    return "failed"
end
M._bike_before = bike_before     -- (for the tests)

-- Share failed detours across walks, but let moving people clear the way.
local failed = {}
local function block_failed(block)
    local now = os.time()
    for map, tiles in pairs(failed) do
        for xy, at in pairs(tiles) do
            if now - at < 90 then
                block[map] = block[map] or {}
                block[map][xy] = true
            else
                tiles[xy] = nil
            end
        end
        if not next(tiles) then failed[map] = nil end
    end
end

-- Only repair the
-- next four moves locally. Never splice into a path owned by the route memo.
local function clear_way(path, i, w, live, opts)
    local j = i
    while j <= i + 3 do
        local mv = path[j]
        if not mv or mv.map ~= w.map then return path end
        if live[mv.x .. "," .. mv.y] then break end
        j = j + 1
    end
    if j > i + 3 then return path end
    local blocker = path[j].x .. "," .. path[j].y
    local dest
    repeat
        j = j + 1
        dest = path[j]
        if not dest or dest.map ~= w.map then return nil, blocker end
    until not live[dest.x .. "," .. dest.y]
    local ro = {}
    for k, v in pairs(opts) do ro[k] = v end
    ro.live, ro.slack, ro.limit = {[w.map] = live}, 0, 256
    local start = {map=w.map, x=w.x, y=w.y, face=State.facing()}
    local target = {map=w.map, x=dest.x, y=dest.y}
    Budget.hold = nil
    local patch = World.route(start, target, ro)
    if not patch then
        ro.limit = 2000
        patch = World.route(start, target, ro)
    end
    if not patch or #patch == 0 then return nil, blocker end
    local result = {}
    for k = 1, i - 1 do result[k] = path[k] end
    for _, mv in ipairs(patch) do result[#result + 1] = mv end
    for k = j + 1, #path do result[#result + 1] = path[k] end
    M.plans_detoured = M.plans_detoured + 1
    return result
end

-- Strength moves these objects away from their recorded tiles.
local function has_boulders(key)
    local map = World.map(key)
    for _, obj in ipairs(map and map.objs or {}) do
        if obj[4] == "STRENGTH_BOULDER" then return true end
    end
    return false
end

local function walk_options(opts, flag, surfing)
    local cut = opts.cut
    if cut == nil and M.can_cut then
        local okC, yes = pcall(M.can_cut)
        cut = okC and yes == true
    end
    return {flag = flag, surf = surfing or opts.surf, trainers = opts.trainers,
        cut = cut, slack = opts.slack, block = M.route_block()}
end

-- ------------------------------------------------------------ planned ahead
-- No walk works its way out standing still: each is
-- planned before it starts - by the one before it, or by the hunt from its
-- spot (data/warmup.lua runs these in the background). All of them ask
-- World.route exactly as M.go will (walk_options), so the walk finds its
-- way there already.

-- A goal's name for the plans that cover it: its map and first tile.
local function goal_tag(goal)
    local t = goal.tiles and goal.tiles[1]
    return tostring(goal.map) .. "|" .. tostring(t and t[1] or goal.x) .. "," .. tostring(t and t[2] or goal.y)
end
M.goal_tag = goal_tag

-- pickup_ahead(map, x, y): what Walker.pickup will look at on arriving
-- there, looked at now (set by play: data/items.lua's survey).
M.pickup_ahead = nil

-- Supply trips clear the pacing Cut override (play.trip_opts). The shop
-- leg starts at the nurse's counter, on land, facing the nurse.
function M.warm_walk(start, goal, opts)
    local flag = State.flag_checker(opts.flags or World.data.flags)
    local path, cost = World.route(start, goal, walk_options(opts, flag, State.surfing() and true))
    -- (and the items lying near where it comes into each map on the way)
    if path and M.pickup_ahead and not opts.noPickup then
        local at = start.map
        for _, mv in ipairs(path) do
            if mv.map ~= at then
                at = mv.map
                pcall(M.pickup_ahead, mv.map, mv.x, mv.y)
            end
        end
    end
    return path, cost
end

-- The Center trips from `start`: the nearest Center and the way to its
-- nurse - and the nearest one in a town with a Mart (shop_skip: data/
-- joey.lua's), with the way on to its counters.
function M.warm_errands(start, opts, shop_skip)
    local flag = State.flag_checker(World.data.flags)
    local trip = {trainers = opts.trainers, surf = opts.surf, slack = opts.slack}
    local walkFlag = State.flag_checker(opts.flags or World.data.flags)
    local center = M.nearest_center(start, flag)
    local shopCenter = M.mart and shop_skip and M.nearest_center(start, flag, shop_skip())
    local function nurse(c)
        local tiles = World.talk_spots(c.key, c.nurse[1], c.nurse[2])
        local path = World.route(start, {map = c.key, tiles = tiles},
            walk_options(trip, walkFlag, State.surfing() and true))
        return path and path[#path], tiles
    end
    if center and (not shopCenter or center.key ~= shopCenter.key) then nurse(center) end
    if not shopCenter then return end
    local last, tiles = nurse(shopCenter)
    if not last then return end
    local shop = shop_of((World.map(shopCenter.key).name:gsub("Pokecenter1F$", "")))
    if not shop then return end
    for _, t in ipairs(tiles) do
        if t[1] == last.x and t[2] == last.y then
            local counter = {map = shopCenter.key, x = t[1], y = t[2], face = t[3]}
            for _, clerk in ipairs(shop.clerks) do
                local goal = {map = shop.key, tiles = World.talk_spots(shop.key, clerk[1], clerk[2])}
                World.route(counter, goal, walk_options(trip, walkFlag, false))
            end
            return
        end
    end
end

-- Both ways of a Joey trip from `start` - the hunt's spot, where it comes
-- back to (home: another tile to come back to - a trip from somewhere
-- else) - and a Center from where his battle leaves it (someone hurt: the
-- hunt heals before it walks back; not with quick - only the two ways).
function M.warm_joey(start, opts, shop_skip, quick, home)
    local trip = {trainers = opts.trainers, surf = opts.surf, slack = opts.slack}
    local joey = World.key_of("Route30")
    home = home or start
    if joey and start.map ~= joey then
        local spots = World.talk_spots(joey, 2, 28)
        local path = M.warm_walk(start, {map = joey, tiles = spots}, trip)
        local last = path and path[#path]
        for _, t in ipairs(spots) do
            if last and last.x == t[1] and last.y == t[2] then
                local back = {map = joey, x = t[1], y = t[2], face = t[3]}
                M.warm_walk(back, {map = home.map, x = home.x, y = home.y}, opts)
                if not quick then M.warm_errands(back, opts, shop_skip) end
            end
        end
    end
end

-- The tiles a Center's PC is used from (as data/teamer.lua and play walk
-- there - the same list, in the same order).
function M.pc_spots(centerKey)
    local PC = package.loaded["data.pc"]
    local m = World.map(centerKey)
    local spots = {}
    if not (PC and PC.PC_TILE and m) then return spots end
    for y = 0, m.h * 2 - 1 do for x = 0, m.w * 2 - 1 do
        if World.coll(centerKey, x, y) == PC.PC_TILE then
            for _, sp in ipairs(World.talk_spots(centerKey, x, y)) do spots[#spots + 1] = sp end
        end
    end end
    return spots
end

-- What follows the walk to a Center's nurse, each walk from the very tile
-- the one before it ends on: the town's Mart, the PC - from the nurse's
-- counter and from the Mart's - and the way on from each of those: to
-- `goal` (the walk the visit interrupted - it goes on from here; not a
-- pace, that one ends at the Center) and opts.warmReturn(from), the
-- caller's own (the hunt's way back to its spot). Queued in the order
-- they're needed; M.go has the one for its goal finished first if it
-- isn't yet.
plan_visit = function(c, opts, goal)
    local okW, Warmup = pcall(require, "data.warmup")
    if not okW or type(Warmup) ~= "table" or not Warmup.plan or not Budget.enabled then return end
    local w = State.where()
    local start = {map = w.map, x = w.x, y = w.y, face = State.facing()}
    local onWater = State.surfing() and true
    local flag = State.flag_checker(opts.flags or World.data.flags)
    -- Where the walk from `from` to one of `tiles` ends: {map, x, y, face}.
    local function ends(from, map, tiles, surfing)
        if #tiles == 0 then return nil end
        local path = World.route(from, {map = map, tiles = tiles}, walk_options(opts, flag, surfing))
        if not path then return nil end
        local last = path[#path] or from
        for _, t in ipairs(tiles) do
            if t[1] == last.x and t[2] == last.y then return {map = map, x = t[1], y = t[2], face = t[3] or last.dir} end
        end
        return nil
    end
    local nurseTiles = World.talk_spots(c.key, c.nurse[1], c.nurse[2])
    local town = World.map(c.key).name:gsub("Pokecenter1F$", "")
    local shop = nil
    -- (whether the bag wants anything is only known at the counter - a
    -- caught Pokemon's item taken there is sold: the short way always)
    if M.mart then
        local okS, sh = pcall(shop_of, town)
        if okS and sh and #sh.clerks > 0 then shop = sh end
    end
    local pcTiles = M.teamer and M.pc_spots(c.key) or {}
    -- (each list worked out again by the plan that needs it: the routes
    -- behind it are kept, so that's only looking them up)
    local function counter() return ends(start, c.key, nurseTiles, onWater) end
    local function counters(at)
        local out, from = {}, {at}
        for _, clerk in ipairs(shop and shop.clerks or {}) do
            local tiles, reached = World.talk_spots(shop.key, clerk[1], clerk[2]), {}
            for _, f in ipairs(from) do
                local e = ends(f, shop.key, tiles, false)
                if e then reached[#reached + 1] = e end
            end
            for _, e in ipairs(reached) do from[#from + 1] = e; out[#out + 1] = e end
        end
        return out
    end
    local function stops()
        local at = counter()
        if not at then return {} end
        local out = {at}
        for _, e in ipairs(counters(at)) do out[#out + 1] = e end
        local n = #out
        for i = 1, n do
            local e = ends(out[i], c.key, pcTiles, false)
            if e then out[#out + 1] = e end
        end
        return out
    end
    if shop then
        for _, clerk in ipairs(shop.clerks) do
            Warmup.plan("visit: " .. goal_tag({map = shop.key, tiles = World.talk_spots(shop.key, clerk[1], clerk[2])}), function()
                local at = counter()
                if at then counters(at) end
            end, false, nil, goal_tag({map = shop.key, tiles = World.talk_spots(shop.key, clerk[1], clerk[2])}))
        end
    end
    if #pcTiles > 0 then
        Warmup.plan("visit: PC", stops, false, nil, goal_tag({map = c.key, tiles = pcTiles}))
    end
    local function from_each(plan)
        local seen = {}
        for _, at in ipairs(stops()) do
            local k = at.map .. "|" .. at.x .. "," .. at.y
            if not seen[k] then
                seen[k] = true
                plan(at)
            end
        end
    end
    if goal and goal.map and not goal.pacing and goal.map ~= c.key then
        local target = goal.tiles and {map = goal.map, tiles = goal.tiles} or {map = goal.map, x = goal.x, y = goal.y}
        Warmup.plan("visit: walk on", function()
            from_each(function(at) M.warm_walk(at, target, opts) end)
        end, false, nil, goal_tag(goal))
    end
    if opts.warmReturn then
        Warmup.plan("visit: way on", function() from_each(opts.warmReturn) end, false, nil, opts.warmGoal)
    end
end

M._plan_visit = function(c, opts, goal) return plan_visit(c, opts, goal) end     -- (for the tests)

-- A walk the caller broke off between two steps (goal.pause - the hunt on
-- its way back, to act on what it has thought out meanwhile): picked up
-- where it was by the next M.go for the same goal, without a new plan.
local paused = nil

-- The looks before a step (health, balls and room, TMs, held items,
-- vitamins) while the hunt paces: what they go by - the party's and the
-- bag's bytes, the map, the battles so far, what the walk may do. A look
-- that found nothing to do isn't made again until one of those changes (each
-- pace ends one walk and starts the next: twice a tile, 10-20 ms a frame on
-- the stream's VPS, 2026-12-22) - or M.LOOK_SECONDS are over: the retries go
-- by time. nil: can't say, look at everything.
-- And not all in one frame: once the frame has had M.LOOK_SHARE seconds of
-- the bot's own work, what's left waits for the next tile (142 late frames
-- in four hours, 2026-12-23) - for M.LOOK_WAITS frames at most, then one a
-- frame all the same. The party's health never waits after a battle or
-- anything else that changed it.
M.LOOK_SECONDS = 5
M.LOOK_SHARE = 0.004
M.LOOK_WAITS = 3
local LOOKED = {{0xDCD7, 0x128}, {0xD84E, 0x100}}     -- (count + 6 party structs; money, badges, TMs, items, balls)
-- (key: as below; party: its share of it, at the last look at the party's
-- health; done: the looks made since the key changed; since: the time slot
-- they began in; waits: frames in a row something was put off)
local looks = {done = {}, waits = 0}
local function look_key(goal, opts, map)
    if not goal.pacing or map ~= goal.map or M.healing or M._supplying or State.gs_where then return nil end
    if not (Budget.enabled and memory and memory.hash_region) then return nil end
    local t = {map, tostring(M.battles), tostring(opts.catch), tostring(opts.trainee), tostring(opts.noSupply)}
    local party
    for _, r in ipairs(LOOKED) do
        local ok, h = pcall(memory.hash_region, r[1] - 0xC000, r[2], "WRAM")
        if not ok or type(h) ~= "string" then return nil end
        t[#t + 1] = h
        party = party or table.concat(t, "|")
    end
    return table.concat(t, "|"), party
end
-- Before a step's looks: what changed since the last ones is due again.
local function looks_due(key, party, thinking)
    local slot = os.time() // M.LOOK_SECONDS
    if looks.key ~= key then
        looks.key, looks.done, looks.since = key, {}, slot
    elseif looks.since ~= slot and looks.done.party and looks.done.supply and looks.done.tms and looks.done.held then
        looks.done, looks.since = {}, slot
    end
    looks.changed = looks.party ~= party
    -- (the balls it wants differ while the round is thought out)
    if looks.thinking ~= thinking then looks.thinking, looks.done.supply = thinking, nil end
    looks.put_off, looks.ran = false, false
end
-- Whether look `name` is made now. key nil: every one, every time.
local function look_now(key, name)
    if not key then return true end
    if looks.done[name] then return false end
    if not (name == "party" and looks.changed) and Budget.spent and Budget.spent() >= M.LOOK_SHARE
        and (looks.waits < M.LOOK_WAITS or looks.ran) then
        looks.put_off = true
        return false
    end
    looks.ran = true
    return true
end
local function looked_at(key, name, party)
    if not key then return end
    looks.done[name] = true
    if party then looks.party = party end
end
-- After them: anything done changed the bytes - then they're all due again.
local function looks_over(key, goal, opts)
    if not key then return end
    if looks.ran then
        looks.waits = 0
        if look_key(goal, opts, State.where().map) ~= key then looks.key = nil end
    elseif looks.put_off and looks.frame ~= Budget.tick then
        looks.waits = looks.waits + 1
    end
    looks.frame = Budget.tick
end

function M.go(goal, opts)
    opts = opts or {}
    local say = opts.say or log
    local flag = State.flag_checker(opts.flags or World.data.flags)
    local avoid = {}            -- tiles that bumped us lately: {[map] = {["x,y"] = plans left}}
    local checkedMap = nil
    local hpState = {}          -- look_after_hp's: Centers that didn't work out, said-so's (the cave's: M._caveSaid)
    hpState.walkGoal = goal     -- (heal_at: where this walk goes on to after a Center visit on the way)
    local cutChecked = false    -- (the Cut-fetch check: once a walk - M.cut_fetch)
    local berryTried = {}       -- (fruit trees gone out of the way for: once a walk - berry_detour)
    local sceneHits, sceneBlock = {}, {}
    local liveMaps = {}
    local liveGoal = opts.slack == 0 or has_boulders(goal.map)
    local bikeState = {}        -- Only this walk's goal and options can use the remaining moves, on the very next iteration.
    local kept, announced
    local peopleWaits = 0
    local tag = goal_tag(goal)
    -- (broken off by the caller a step ago - goal.pause: on from there)
    if paused then
        if paused.tag == tag then kept, announced = paused, true end
        paused = nil
    end
    local startedOn = State.where().map
    -- (the walk TO a pacing spot - from another map, from further off on its
    -- own map (goal.approach), or picked up after a pause - follows its plan
    -- onto the spot's tile: the pacing's own rules (stay in the grass, where
    -- people stand right now) are for the paces there, and would mean a new
    -- search on arriving in the map)
    local arriving = goal.pacing and (startedOn ~= goal.map or kept ~= nil or goal.approach == true)
    for plan = 1, opts.max_plans or 200 do
        -- (the launcher's Stop: between moves - a battle is finished first)
        if M.should_stop and M.should_stop() then return false, "stopped" end
        if opts.done and opts.done() then return true end
        -- (between moves, on the map: the launcher's autosave, when it's time)
        if M.on_walk and not State.in_battle() then pcall(M.on_walk) end
        local rest = kept
        kept = nil
        local where0 = State.where()
        if not State.in_battle() and real_script() and M.on_scene_tile(where0.map, where0.x, where0.y) then
            local k = where0.map .. "|" .. where0.x .. "," .. where0.y
            sceneHits[k] = (sceneHits[k] or 0) + 1
            if sceneHits[k] == M.SCENE_HITS then
                rest = nil
                sceneBlock[where0.map] = sceneBlock[where0.map] or {}
                sceneBlock[where0.map][where0.x .. "," .. where0.y] = true
                say(string.format("(A cutscene on %s %d,%d keeps sending me back - that way is closed for now.)",
                    World.map(where0.map).name, where0.x, where0.y))
            end
        end
        Budget.lap("before the walk")
        local stop = interruptions(opts)
        Budget.lap("interruptions")
        if stop == "trainer" then
            say("Trainer battle at " .. where0.map .. " " .. where0.x .. "," .. where0.y .. ". Last moves: " .. M.trail_text())
            local near = M.trainers_near(where0.map, where0.x, where0.y, flag)
            say(#near > 0 and ("Trainers in line with that tile: " .. table.concat(near, "; ")) or "No trainer in the data is in line with that tile.")
        end
        if stop then return false, stop end
        local look, lookParty = look_key(goal, opts, where0.map)
        if look then looks_due(look, lookParty, goal.onMoving ~= nil) end
        -- (the lead low on HP, someone poisoned: a Center in reach, else
        -- the bag - not while already on the way to a Center or Mart)
        if look_now(look, "party") then
            if M.bag and not M.healing then
                stop = look_after_party(hpState, opts, say, flag)
                if stop then return false, stop end
            end
            looked_at(look, "party", lookParty)
        end
        Budget.lap("party health")
        if look_now(look, "supply") then
            if M.supply and opts.catch and not M.healing and not M._supplying and not opts.noSupply then
                local C = package.loaded["data.contest"]
                if not (C and C.running and C.running()) then
                    local okS, what = pcall(M.supply.short, goal.pacing and goal.onMoving ~= nil and where0.map == goal.map)
                    if okS and what then
                        M._supplying = true
                        local okF, stopF, did = pcall(M.supply.fix, opts, what, say)
                        M._supplying = false
                        -- (an error in the trip: the Center's flags back - else the
                        -- walks after it would never heal; review, 2026-11-16)
                        if not okF then M.healing = false; M._cutFetching = false end
                        if okF and stopF then return false, stopF end
                        if not okF then say("(Getting balls / box room went wrong: " .. tostring(stopF) .. ")") end
                        if okF and did then goto continue end     -- (somewhere else now: plan again)
                    end
                end
            end
            looked_at(look, "supply")
        end
        -- (TMs: taught before the next step when the TM pocket or a
        -- fighter changed - M.tms, set by play; not on a Center / Mart
        -- trip, not in the Bug Contest)
        Budget.lap("supply")
        if look_now(look, "tms") then
            if M.tms and not M.healing and not M._supplying and not opts.noSupply then
                local C = package.loaded["data.contest"]
                if not (C and C.running and C.running()) then
                    local okT, why = pcall(M.tms, say)
                    if not okT then say("(TM teaching went wrong: " .. tostring(why) .. ")") end
                end
            end
            looked_at(look, "tms")
        end
        Budget.lap("TMs")
        if look_now(look, "held") then
            if M.held and not M.healing and not M._supplying and not opts.noSupply then
                local C = package.loaded["data.contest"]
                if not (C and C.running and C.running()) then
                    local okH, why = pcall(M.held, say)
                    if not okH then say("(Held items went wrong: " .. tostring(why) .. ")") end
                    -- (vitamins and PP Ups: used once in the bag - M.boost, set by play)
                    if M.boost then
                        local okB, whyB = pcall(M.boost, say)
                        if not okB then say("(Vitamins / PP Ups went wrong: " .. tostring(whyB) .. ")") end
                    end
                end
            end
            looked_at(look, "held")
        end
        looks_over(look, goal, opts)
        Budget.lap("held items")
        -- (right past a Center's door with PP low: in for a top-up)
        if topup_ok(goal, opts) then
            local tw = State.where()
            local key = M.center_door_near(tw.map, tw.x, tw.y)
            if key and not (hpState.topped and hpState.topped[key]) and not (hpState.skip and hpState.skip[key]) then
                local why = M.topup_why()
                if why then
                    hpState.topped = hpState.topped or {}
                    hpState.topped[key] = true
                    local c = M.center_info({map = tw.map, x = tw.x, y = tw.y, face = State.facing()}, key, flag)
                    if c and c.steps <= M.TOPUP_MAX_STEPS then
                        say(string.format("%s and the %s is right here (%d steps to the nurse) - popping in.", why:gsub("^%l", string.upper), M.center_name(key), c.steps))
                        stop = heal_at(c, hpState, opts, say)
                        if stop then return false, stop end
                    end
                end
            end
        end
        local w = State.where()
        -- (a pace in the grass that turned into a trip - the Center for
        -- balls or room, a heal: back to the caller from where the trip
        -- ended. Its way back to its spot is planned; this pace's own tile
        -- isn't.)
        if goal.pacing and startedOn == goal.map and w.map ~= goal.map then return true, "away" end
        local reached, face = at_goal(goal, w)
        if reached then
            if not face then return true end
            M.face(face)
            -- (turning must not have stepped us off the goal - if it did,
            -- walk back and try again)
            if at_goal(goal, State.where()) then return true end
        end
        Budget.lap("top-up")
        if checkedMap ~= w.map then
            -- (The game refreshes its copy of the tiles around you as you
            -- move - right after a warp or a forced step it can lag a
            -- moment: look again before calling it wrong.)
            local ok, why = data_matches()
            for _ = 1, 3 do
                if ok then break end
                waiting("the map's tiles don't match yet: " .. tostring(why), w)
                frames(30)
                w = State.where()
                ok, why = data_matches()
            end
            if not ok then
                say(string.format("Map data doesn't match the game on %s (%s) - stopping.", w.map, why))
                return false, "data"
            end
            checkedMap = w.map
            if opts.on_map then opts.on_map(w.map) end
            -- (items lying close by on this map - data/items.lua; not on the
            -- way to a Center, not while picking one up)
            if M.pickup and not M.healing and not opts.noPickup then
                local okP, got = pcall(M.pickup, opts)
                -- (said, not swallowed: a HANG or STALL in there went unseen -
                -- the replay's stall_hang_s2_j0, 2026-12-01)
                if not okP then say("(Picking up items went wrong: " .. tostring(got) .. ")") end
                if okP and got then w = State.where(); checkedMap = w.map end
            end
        end
        Budget.lap("map check, pick-ups")
        -- Where people are now (and tiles that bumped us lately).
        local bumps = {}
        for k, left in pairs(avoid[w.map] or {}) do
            if left > 0 then bumps[k] = true; avoid[w.map][k] = left - 1 end
        end
        local function occupancy()
            local tiles = State.people()
            for k in pairs(bumps) do tiles[k] = true end
            return tiles
        end
        local live = occupancy()
        Budget.lap("people")
        -- (goal.pacing: a step of the hunt's loop round the grass - once on
        -- that map, the way that stays in the grass, not out and back in
        -- over a ledge)
        -- (Cut trees: opts.cut, else M.can_cut - nil leaves it to
        -- World.can_cut; the trees in M.uncuttable are walls, the rest still cut)
        local pacing = goal.pacing and w.map == goal.map and not arriving or nil
        local liveOnly = pacing or liveGoal or has_boulders(w.map)
        local routeOpts = walk_options(opts, flag, State.surfing() and true)
        local cut = routeOpts.cut
        routeOpts.pacing = pacing
        routeOpts.live = (liveOnly or liveMaps[w.map]) and {[w.map] = live} or nil
        local here0 = {map = w.map, x = w.x, y = w.y, face = State.facing()}
        local path, why, cutNow
        if rest and not liveOnly and rest.cut == cut and rest.surf == opts.surf
            and rest.trainers == opts.trainers and rest.slack == opts.slack then
            -- 2026-12-20: after handling a call or battle the interrupted
            -- move may still be pending, or it may already have landed.
            local first = rest.first
            if rest.pending and at_goal(rest.path[first], w) then
                first = first + 1
            elseif not at_goal(rest.at, w) then
                first = nil
            end
            if first and rest.path[first] then
                path = {}
                for j = first, #rest.path do path[#path + 1] = rest.path[j] end
            end
        end
        if path then
            M.plans_reused = M.plans_reused + 1
            goto planned
        end
        -- (a plan for this very walk still in the making - it starts sooner
        -- than its plan was done, or goes on after a Center visit on the
        -- way: the rest of that plan now, rather than the same search again
        -- from the start)
        do
            local warm = package.loaded["data.warmup"]
            -- (only as far as the way from here needs it - it's known once the
            -- plan got to this very tile - and only for a walk that asks for
            -- the way as the plan did: not round where people stand right now)
            if type(warm) == "table" and warm.finish_covering and not routeOpts.live and not pacing and warm.planning() then
                warm.finish_covering(tag, "walker.go to " .. tostring(World.map(goal.map) and World.map(goal.map).name or goal.map),
                    function() return World.route(here0, goal, routeOpts, true) == true end)
            end
        end
        ::search::
        routeOpts.block = M.route_block(sceneBlock)
        if not routeOpts.live then block_failed(routeOpts.block) end
        M.plans = M.plans + 1
        path, why = World.route(here0, goal, routeOpts)
        Budget.lap("route")
        if not path and not routeOpts.live then
            -- A recorded object may have moved away in the game.
            routeOpts.live = {[w.map] = live}
            goto search
        end
        -- (cut nil: World.can_cut decides - play sets that one, not M.can_cut;
        -- review, 2026-11-15: checking cut == false alone never fired)
        cutNow = cut
        if cutNow == nil then cutNow = World.cut_ok and World.cut_ok({}) or false end
        if cutNow == false and opts.cut == nil and not cutChecked and M.cut_fetch and not M.healing and not M._cutFetching
            and hive_badge() and os.time() - (M.cutFetchFailed or -math.huge) >= M.CUT_FETCH_RETRY then
            cutChecked = true
            local ro = {}
            for k, v in pairs(routeOpts) do ro[k] = v end
            ro.cut = true
            local pathCut = World.route(here0, goal, ro)
            if pathCut and (not path or #path - #pathCut >= M.CUT_FETCH_SAVES) then
                say(string.format("A Cut tree is in the way (%s) - fetching the HM slave for it.",
                    path and string.format("%d steps round it, %d through", #path, #pathCut) or "no other way"))
                M._cutFetching = true
                -- (the walk to the PC isn't this walk: none of its done-check,
                -- plan limit or pacing - review, 2026-11-15)
                local fo = {}
                for k, v in pairs(opts) do fo[k] = v end
                fo.done, fo.max_plans, fo.bike, fo.cut = nil, nil, nil, nil
                -- (settled first - a battle or a call that comes now is the
                -- plan's to handle, then this again; the Route 35 replay)
                local came = State.settle and State.settle(8, 240)
                if came then M._cutFetching = false; cutChecked = false; goto continue end
                local okF, got, whyF = pcall(M.cut_fetch, fo)
                M._cutFetching = false
                if not okF then got, whyF = false, tostring(got) end
                if got == true then goto continue end            -- (plan again: Cut works now)
                if type(got) == "string" then return false, got end   -- (a stop - a shiny, a whiteout...)
                -- (a battle or a call broke in: not a failed fetch - again
                -- once the plan's top has dealt with it)
                local w2 = tostring(whyF or "")
                if w2:find("battle started", 1, true) or w2:find("script started", 1, true) or State.in_battle() then
                    cutChecked = false
                    goto continue
                end
                M.cutFetchFailed = os.time()
                say("(Couldn't get a Cut user into the party: " .. tostring(whyF or "?") .. " - going on without Cut.)")
            end
        end
        ::planned::
        if not path then
            -- Someone in the only way? Give them a moment. (Not when a
            -- cutscene closed it: no waiting for that.)
            if next(sceneBlock) then
                return false, "no route: a cutscene keeps sending me back"
            -- Live coordinates include displaced rocks. A route found by
            -- removing them doesn't mean a pedestrian will clear the way.
            elseif next(live) and not has_boulders(w.map) then
                -- (only when the people ARE what's in the way: no way even
                -- without them - no waiting; and not for ever - the Route 35
                -- replay, 2026-11-16: 200 silent waits for a trainer who
                -- wasn't in the way)
                local ro = {}
                for k, v in pairs(routeOpts) do ro[k] = v end
                ro.live = {}
                if not World.route(here0, goal, ro) then return false, "no route: " .. tostring(why) end
                -- (also the last bit of the walk to the spot, once on its map)
                if goal.pacing and w.map == goal.map then
                    waiting("someone in the way of a pace", goal)
                    frames(20)
                    return true, "skipped: someone in the way"
                end
                peopleWaits = peopleWaits + 1
                if peopleWaits > M.PEOPLE_WAITS then return false, "no route: someone stays in the only way" end
                if peopleWaits == 1 then say("(Someone's in the only way - waiting a moment for them to move.)") end
                waiting("someone in the only way", goal)
                frames(60)
            else
                return false, "no route: " .. tostring(why)
            end
        else
            -- (a short way on this map - pacing, back to the grass loop - isn't news)
            if plan == 1 and not announced and (goal.map ~= w.map or #path > 15) then
                announced = true
                local route = World.describe(path, w.map)
                say(string.format("Walking to %s (%d steps%s).", World.map(goal.map).name, #path, route ~= "" and ": " .. route or ""))
            end
            -- (on the Bicycle first, if this plan is worth it - M.bike; the
            -- Pack was open: plan again from where we are, a call or a
            -- battle may have come in meanwhile)
            -- (a fruit tree up to B.DETOUR steps off the way: there first -
            -- the step beside it picks it, then a new plan to the goal)
            Budget.lap("after the route")
            local detour = berry_detour(path, here0, goal, routeOpts, opts, berryTried)
            if detour then path = detour end
            Budget.lap("berries")
            local biked = bike_before(path, w, opts, say, bikeState)
            -- Follow it until the map changes or something unexpected happens.
            local planMap = w.map
            local i = 1
            while not biked and i <= #path do
                if not liveOnly and (i > 1 or not routeOpts.live) then
                    if i > 1 then live = occupancy() end
                    local repaired, blocker = clear_way(path, i, w, live, routeOpts)
                    if not repaired then
                        failed[w.map] = failed[w.map] or {}
                        failed[w.map][blocker] = os.time()
                        liveMaps[w.map] = true
                        here0 = {map=w.map, x=w.x, y=w.y, face=State.facing()}
                        routeOpts.live = {[w.map] = live}
                        goto search
                    end
                    path = repaired
                end
                local mv = path[i]
                -- (the next move rides along while it's on this map and plan)
                if M.should_stop and M.should_stop() then return false, "stopped" end
                local nextMv = path[i + 1]
                if mv.map ~= planMap then nextMv = nil end   -- (this move leaves the map: check the next map first)
                local more = i < #path
                if i == #path and goal.then_dir and mv.kind == "step" and at_goal(goal, mv) then
                    nextMv, more = {dir = goal.then_dir}, true
                end
                -- (a Cut tree next: stop on the tile before it - held on, the
                -- way just bumps into the tree)
                if nextMv and (nextMv.kind == "cut" or nextMv.kind == "surf" or nextMv.kind == "whirl"
                    or nextMv.kind == "climb" or nextMv.kind == "slide") then nextMv, more = nil, false end
                Budget.lap("before the move")
                local berryHere = mv.kind ~= "cut" and mv.kind ~= "surf" and mv.kind ~= "whirl" and berry_beside(mv, opts)
                if berryHere then nextMv, more = nil, false end
                Budget.lap("berry beside")
                local r
                if mv.kind == "cut" then r = do_cut(mv, nextMv, more)
                elseif mv.kind == "surf" then r = do_surf(mv, nextMv, more)
                elseif mv.kind == "whirl" then r = do_whirl(mv, nextMv, more)
                elseif mv.kind == "climb" then r = do_climb(mv, nextMv, more)
                elseif mv.kind == "slide" then r = do_slide(mv, nextMv, more)
                else r = do_move(mv, nextMv, more, pacing and goal.onMoving) end
                remember(mv, r)
                if r == "nocut" then
                    -- (remembered: no walk tries this tree again - review, 2026-11-15)
                    M.uncuttable[mv.map .. " " .. mv.x .. "," .. mv.y] = true
                    say(string.format("(Couldn't cut the tree at %d,%d - planning round it from now on.)", mv.x, mv.y))
                    frames(10)
                    break
                end
                if r ~= "ok" and r ~= "interrupted" then
                    local now = State.where()
                    say(string.format("(%s: going %s from %d,%d to %d,%d, I'm at %d,%d - planning again.)", r, mv.dir, w.x, w.y, mv.x, mv.y, now.x, now.y))
                end
                if r == "blocked" then
                    local tx, ty = w.x + World.DIRS[mv.dir].dx, w.y + World.DIRS[mv.dir].dy
                    avoid[w.map] = avoid[w.map] or {}
                    avoid[w.map][tx .. "," .. ty] = 3
                    frames(10)
                    break
                elseif r == "interrupted" or (r == "ok" and mv.map ~= planMap) then
                    if not liveOnly and not detour then
                        local pending = r == "interrupted"
                        kept = {at = pending and w or mv, path = path, first = pending and i or i + 1,
                            pending = pending, cut = cut, surf = opts.surf,
                            trainers = routeOpts.trainers, slack = routeOpts.slack}
                    end
                    break
                elseif r ~= "ok" then
                    break
                end
                w = State.where()
                i = i + 1
                -- (picked or not, we stood still: plan again from here)
                if berryHere then pick_berry(w); break end
                -- (the caller wants a word - goal.pause, this walk's own, never
                -- a walk made on the way: the rest of the way kept for the
                -- next M.go to the same goal. Only a plan that can be kept:
                -- not one made round where people stand right now.)
                if goal.pause and i <= #path and not liveOnly and not detour and goal.pause() then
                    paused = {tag = tag, at = mv, path = path, first = i, pending = false, cut = cut, surf = opts.surf,
                        trainers = routeOpts.trainers, slack = routeOpts.slack}
                    return true, "paused"
                end
                -- (a Center's door close by and PP low: plan again - the
                -- top-up check above takes it)
                if more and topup_ok(goal, opts) then
                    local key = M.center_door_near(w.map, w.x, w.y)
                    if key and not (hpState.topped and hpState.topped[key]) and not (hpState.skip and hpState.skip[key]) and M.topup_why() then break end
                end
            end
        end
        ::continue::
    end
    return false, "stuck"
end

-- Walk up to the person at (x, y) on a map and face them (across a
-- counter if there is one) - then the caller presses A.
function M.go_talk(map, x, y, opts)
    local spots = World.talk_spots(map, x, y)
    if #spots == 0 then return false, "nowhere to talk from" end
    return M.go({map = map, tiles = spots}, opts)
end

return M
