-- play.lua - the playthrough bot as one module, for the launcher (and
-- story_run.lua): plays the story (data/story_steps.lua) from wherever the
-- save is, with the player's settings - see M.FIELDS. Battles, healing,
-- shopping, catching, the team and training as the data/ modules do them.
--
-- M.run(dir, settings, hooks) - dir: the modules folder; hooks.say(text)
-- for each log line, hooks.should_stop() checked between moves (a battle
-- under way is finished first), hooks.on_encounter(species, level, atk,
-- def, spe, spc, shiny) for each wild one. Returns ok, why, a summary line.

local M = {}

-- The hunt or evolving going wrong (not Stop, a shiny, full boxes): picked
-- up again this many times an hour, then it stops (a loop is a bug).
M.RECOVER_PER_HOUR = 5

-- Every setting: key, its default, and for the launcher a label, a kind
-- ("choice", "check", "number"), choices or limits. Stored in the
-- settings file as "play_<key>".
M.FIELDS = {
    {key = "mode", default = "testing", kind = "choice", label = "Mode",
        choices = {{"testing", "Testing - regular Pokemon may join"}, {"stream", "Stream - shinies only"}}},
    {key = "testShiny", default = false, kind = "check", label = "Testing: regular Pokemon count as shiny - the hunt catches them too (off in Stream mode)"},
    {key = "starter", default = "TOTODILE", kind = "choice", label = "Starter",
        choices = {{"TOTODILE", "Totodile"}, {"CYNDAQUIL", "Cyndaquil"}, {"CHIKORITA", "Chikorita"}}},
    {key = "lowHp", default = 30, kind = "number", label = "Heal when the lead is under (% HP)", min = 5, max = 95},
    {key = "centerNear", default = 150, kind = "number", label = "A Pokemon Center counts as close within (steps)", min = 0, max = 2000},
    {key = "caveHealthy", default = 50, kind = "number", label = "In caves, fight on while the others have (% HP)", min = 0, max = 100},
    {key = "centerBeforeBadge", default = true, kind = "check", label = "Before the first badge, always heal at a Center"},
    {key = "shop", default = true, kind = "check", label = "Shop at the Mart after healing"},
    {key = "potions", default = 5, kind = "number", label = "Potions to keep", min = 0, max = 30},
    {key = "antidotes", default = 3, kind = "number", label = "Antidotes to keep", min = 0, max = 30},
    {key = "moneyFloor", default = 500, kind = "number", label = "Never spend below ($)", min = 0, max = 999999},
    {key = "minBalls", default = 10, kind = "number", label = "Balls alone: only if it can buy at least", min = 1, max = 99},
    {key = "battleHeal", default = 25, kind = "number", label = "In battle, use a potion under (% HP; 0 = never)", min = 0, max = 90},
    {key = "catch", default = true, kind = "check", label = "Catch shinies (sleep, safe weakening, balls)"},
    {key = "catchHp", default = 40, kind = "number", label = "Weaken a shiny to (% HP) before the balls", min = 1, max = 100},
    {key = "itemCatch", default = true, kind = "check", advanced = true,
        label = "Catch wild Pokemon holding a valuable item (Nugget, Big Mushroom...) - the item is sold"},
    {key = "streamNames", default = true, kind = "check", label = "Draw the next shiny's nickname from chat"},
    {key = "trainMargin", default = 2, kind = "number", label = "Train to the next big fight's top level +", min = 0, max = 20},
}

function M.defaults()
    local s = {}
    for _, f in ipairs(M.FIELDS) do s[f.key] = f.default end
    return s
end

-- A value checked against its field: (value, nil) or (nil, why).
function M.check(field, raw)
    if field.kind == "check" then return raw == true or raw == "true" end
    if field.kind == "choice" then
        for _, c in ipairs(field.choices) do if raw == c[1] or raw == c[2] then return c[1] end end
        return nil, field.label .. ": not one of the choices"
    end
    local n = tonumber(raw)
    if n == nil or n ~= math.floor(n) then return nil, field.label .. ": a whole number, please" end
    if n < field.min or n > field.max then return nil, string.format("%s: between %d and %d", field.label, field.min, field.max) end
    return n
end

-- From the settings store (data/gui_settings.lua's get_text/set/save):
-- every field, its stored value if it's valid, else the default.
function M.load_settings(store)
    local s = M.defaults()
    for _, f in ipairs(M.FIELDS) do
        local raw = store.get_text("play_" .. f.key)
        if raw ~= nil and raw ~= "" then
            local v = M.check(f, raw)
            if v ~= nil then s[f.key] = v end
        end
    end
    return s
end

function M.save_settings(store, s)
    for _, f in ipairs(M.FIELDS) do
        local v = s[f.key]
        if f.kind == "check" then v = v and "true" or "false" end
        store.set("play_" .. f.key, tostring(v))
    end
    store.save()
end

local LINES = {
    TOTODILE = {"TOTODILE", "CROCONAW", "FERALIGATR"},
    CYNDAQUIL = {"CYNDAQUIL", "QUILAVA", "TYPHLOSION"},
    CHIKORITA = {"CHIKORITA", "BAYLEEF", "MEGANIUM"},
}
local function cap(n) return n:sub(1, 1) .. n:sub(2):lower() end

-- The story's steps for another starter: its Poke Ball in Elm's lab, its
-- flag, its name.
function M.steps_for_starter(steps, starter)
    if starter == "TOTODILE" then return steps end
    local name = cap(starter)
    for _, st in ipairs(steps) do
        if st.done == "EVENT_GOT_TOTODILE_FROM_ELM" then st.done = "EVENT_GOT_" .. starter .. "_FROM_ELM" end
        st.name = st.name:gsub("Totodile", name)
        local isBall = st.done == "EVENT_GOT_" .. starter .. "_FROM_ELM"
        for _, a in ipairs(st.actions or {}) do
            if a.talk and a.talk[2] == "TotodilePokeBallScript" then a.talk[2] = name .. "PokeBallScript" end
            -- (the soft-reset gift and the tile in front of its ball: Cyndaquil
            -- 6,3 - Totodile 7,3 - Chikorita 8,3, so 6,4 / 7,4 / 8,4)
            if a.gift == "totodile" then a.gift = starter:lower() end
            if isBall and a.go and a.go[1] == "ElmsLab" and a.go[2] == 7 and a.go[3] == 4 then
                a.go = {"ElmsLab", starter == "CYNDAQUIL" and 6 or 8, 4}
            end
        end
    end
    return steps
end

-- The steps (or sections) for this game: Crystal's own (game = "crystal")
-- dropped on Gold/Silver and theirs (game = "gs") on Crystal; Gold/Silver's
-- section 8 ends with the Dragon Fang (Clair's badge in the Dragon's Den),
-- not the Dratini, so flags that wait on it wait on that instead.
local GS_FLAGS = {EVENT_GOT_DRATINI = "EVENT_DRAGONS_DEN_B1F_DRAGON_FANG"}
local GS_NO_GIFTS = {oddEgg = true, dratini = true}
function M.for_game(list, game)
    local gs = game == "gold" or game == "silver"
    local out = {}
    for _, st in ipairs(list) do
        if st.game == nil or (st.game == "gs") == gs then
            if gs then
                for _, k in ipairs({"done", "gym", "passed"}) do
                    if type(st[k]) == "string" and GS_FLAGS[st[k]] then st[k] = GS_FLAGS[st[k]] end
                end
                if type(st.done) == "table" and GS_FLAGS[st.done.flag] then st.done.flag = GS_FLAGS[st.done.flag] end
                -- (sections: Crystal's own gifts out; the Game Corners' prizes
                -- differ - Ekans/Sandshrew, Dratini, Mr. Mime, Eevee - and
                -- aren't bought on Gold/Silver yet)
                if st.gifts then
                    local g = {}
                    for _, k in ipairs(st.gifts) do if not GS_NO_GIFTS[k] then g[#g + 1] = k end end
                    st.gifts = g
                end
                st.prizes, st.prizesBlock = nil, nil
                -- (Route 36: Crystal added a grass patch on the Violet side
                -- of the Sudowoodo; Gold/Silver's only grass is behind it -
                -- hunted once it's fought, with Route 37. The Gold run,
                -- 2026-12-09: "No way to Route36" and back to a Center, 44
                -- hours before Falkner)
                if st.maps and st.gym == "EVENT_BEAT_FALKNER" then
                    local m = {}
                    for _, k in ipairs(st.maps) do if k ~= "ROUTE_36" then m[#m + 1] = k end end
                    st.maps = m
                elseif st.maps and st.gym == "EVENT_BEAT_MORTY" then
                    local has = false
                    for _, k in ipairs(st.maps) do if k == "ROUTE_36" then has = true end end
                    if not has then st.maps[#st.maps + 1] = "ROUTE_36" end
                    st.locked = st.locked or {}
                    st.locked.ROUTE_36 = "EVENT_FOUGHT_SUDOWOODO"
                end
            end
            out[#out + 1] = st
        end
    end
    return out
end

-- The YES/NO answers for the starter: YES to the chosen one, NO to the rest.
function M.answers_for_starter(answers, starter)
    for _, a in ipairs(answers) do
        if a[1] == "totodile" or a[1] == "cyndaquil" or a[1] == "chikorita" then a[2] = (a[1] == starter:lower()) end
    end
end

-- Read only: the current section's goals (data/goals.lua) from the save,
-- line by line to say(). Presses nothing.
-- Which game is loaded: "crystal", "gold", "silver" (English), or nil and why.
-- Gold and Silver share their maps (data/world_data_gold.lua); each has its
-- own wild Pokemon (data/battle_data_gold.lua / _silver.lua). The modules keep
-- Crystal's RAM addresses: State.use_gold_silver moves them (data/gs_wram.lua).
local GAMES = {[0x54] = "crystal", [0x55] = "gold", [0x58] = "silver"}
function M.game()
    local version, region = memory.readbyte(0x141), memory.readbyte(0x142)
    local g = GAMES[version]
    if g == nil or region == 0x4A or region == 0x4B then return nil, "Not Pokemon Crystal, Gold or Silver (English)." end
    return g
end
function M.data_files(dir, game)
    if game == "crystal" then return dir .. "data/world_data.lua", dir .. "data/battle_data.lua" end
    return dir .. "data/world_data_gold.lua", dir .. "data/battle_data_" .. game .. ".lua"
end

function M.show_goals(dir, s, say)
    say = say or print
    for _, name in ipairs({"data.world", "data.game_state", "data.collection", "data.goals", "data.pokemon_names"}) do package.loaded[name] = nil end
    local World = require("data.world")
    local State = require("data.game_state")
    local Collection = require("data.collection")
    local Goals = require("data.goals")
    local okNames, Names = pcall(require, "data.pokemon_names")
    if not okNames then Names = {} end
    local game, why = M.game()
    if not game then say(why); return end
    State.use_gold_silver(game ~= "crystal")
    local worldFile, battleFile = M.data_files(dir, game)
    World.load(dofile(worldFile))
    local battleData = dofile(battleFile)
    Collection.setup(State, battleData.charmap)
    require("data.family").setup(battleData.evos)
    if not Collection.readSram then say("No save-RAM memory domain in this BizHawk core."); return end
    Collection.ALL_SHINY = s.mode ~= "stream" and s.testShiny == true
    Goals.TEST_FORMS = Collection.ALL_SHINY and tonumber(s.testForms) or nil
    Goals.setup(battleData, Names)
    Goals.flag = function(f) local n = World.data.flags[f]; return n ~= nil and State.flag(n) end
    Goals.read8 = function(a) return State.read8(a) end
    local sections = M.for_game(dofile(dir .. "data/sections.lua"), M.game())
    local section = Goals.current(sections, function(f) local n = World.data.flags[f]; return n ~= nil and State.flag(n) end)
    if not section then say("Every section's gym is beaten - no section left in data/sections.lua."); return end
    local all, bad = Collection.all()
    local plan = Goals.plan(section, all, {})
    for _, l in ipairs(Goals.describe(section, plan)) do say(l) end
    local have = {}
    for _, f in ipairs(plan.forms) do if f.have then have[#have + 1] = Goals.name(f.species) end end
    if #have > 0 then say("Have: " .. table.concat(have, ", ") .. ".") end
    if #bad > 0 then say("(Boxes that didn't read - normal before the first save: " .. table.concat(bad, ", ") .. ".)") end
    if Collection.ALL_SHINY then say("(Testing switch on: regular Pokemon count as shiny and the hunt catches a regular one of each species still needed. The team's rules stay: specialists are real shinies only; a regular HM slave stands in until a real shiny one.)") end
    return plan
end

-- The testing switch's catches outside the hunt (Walker.extra_catch): only
-- with at least this many balls - the rest kept for the story and the hunt.
M.EXTRA_CATCH_MIN_BALLS = 5
function M.run(dir, s, hooks)
    hooks = hooks or {}
    -- Nothing in the Lua Console while the launcher listens: its say() writes every line to the log file (and the
    -- overlay), its log() the modules' own notes to the file only. Run
    -- without the launcher: the console, as before.
    local console = AutocrystalConsolePrint or print
    local function say(t)
        if hooks.say then pcall(hooks.say, t) else console(os.date("%H:%M:%S ") .. t) end
    end
    local function print(t)
        if hooks.log then pcall(hooks.log, t) elseif not hooks.say then console(tostring(t)) end
    end
    -- BizHawk keeps required modules between runs: drop ours.
    for _, name in ipairs({"data.world", "data.game_state", "data.walker", "data.button_wait", "data.pokemon_names",
        "data.fighter", "data.bag", "data.mart", "data.story", "data.story_steps", "data.screen",
        "data.collection", "data.pc", "data.team", "data.teamer", "data.moveset", "data.items", "data.held", "data.potions", "data.tms",
        "data.warmup", "data.field_hunt", "data.hunt_planner", "data.sweet_spot", "data.item_farm", "data.callers", "data.soft_reset",
        "data.farfetchd",
        -- (section 3's new modules - review, 2026-11-15: a restart must reload them too)
        "data.bike", "data.radio", "data.game_corner", "data.contest"}) do
        package.loaded[name] = nil
    end
    -- No stutter at 1x: long searches let frames pass
    -- (data/frame_budget.lua) - in BizHawk only, never in the offline tests.
    -- (BizHawk's own functions are userdata to type(), not "function": just there or not)
    if client and client.screenwidth ~= nil and event and event.onframeend ~= nil then
        pcall(function() require("data.frame_budget").start() end)
    end
    local Mem = require("data.memory")
    local ButtonWait = require("data.button_wait")
    local World = require("data.world")
    local State = require("data.game_state")
    local Walker = require("data.walker")
    local Fighter = require("data.fighter")
    local Bag = require("data.bag")
    local Mart = require("data.mart")
    local Story = require("data.story")
    local Collection = require("data.collection")
    local PC = require("data.pc")
    local Team = require("data.team")
    local Teamer = require("data.teamer")
    local okNames, Names = pcall(require, "data.pokemon_names")
    if not okNames then Names = {} end
    local Goals, section      -- (the section and its goals: set below)

    local version, region = memory.readbyte(0x141), memory.readbyte(0x142)
    local game, whyNot = M.game()
    if not game then
        say("This is for Pokemon Crystal, Gold or Silver (English) only.")
        return false, "not Crystal/Gold/Silver", whyNot
    end
    M.GAME = game
    State.use_gold_silver(game ~= "crystal")
    if game ~= "crystal" then say("Pokemon " .. (game == "gold" and "Gold" or "Silver") .. " detected.") end
    Mem.SetRomBankAddress(game == "crystal" and "Crystal" or "Gold")
    ButtonWait.setup(version, region)
    ButtonWait.register(Mem)
    -- Gold/Silver: the modules hook Crystal's routines - each address moved to
    -- the same routine there (data/gs_rom.lua); one Gold/Silver lacks isn't
    -- hooked (its wait just never fires). ButtonWait has its own (above).
    if game ~= "crystal" then
        local realMem, romMap, col = Mem, require("data.gs_rom"), game == "gold" and 1 or 2
        Mem = setmetatable({RegisterROMHook = function(addr, ...)
            local t = addr and romMap[addr]
            local to = t and t[col]
            if to == nil then
                print(string.format("(no Gold/Silver hook for Crystal $%06X - left out)", addr or -1))
                return
            end
            if to < 0 then return end
            return realMem.RegisterROMHook(to, ...)
        end}, {__index = realMem})
    end
    local worldFile, battleFile = M.data_files(dir, game)
    World.load(dofile(worldFile))
    local battleData = dofile(battleFile)
    require("data.screen").setup(State, Mem, battleData.charmap)
    Fighter.setup(battleData, State, ButtonWait, Mem, Names, print)
    Bag.setup(battleData, State, ButtonWait, Mem, Names, print)
    Mart.setup(battleData, State, ButtonWait, Mem, print)
    Collection.setup(State, battleData.charmap)
    PC.setup(State, ButtonWait, Mem, Names, print)
    Team.setup(battleData, Names)
    -- (one ID per Pokemon that survives evolving: data/family.lua)
    package.loaded["data.family"] = nil
    require("data.family").setup(battleData.evos)

    -- The settings.
    Team.SHINY_ONLY = s.mode == "stream"
    -- (the testing switch: every Pokemon counts as shiny - never in Stream mode)
    Collection.ALL_SHINY = s.mode ~= "stream" and s.testShiny == true
    local starterLine = {}
    for _, n in ipairs(LINES[s.starter] or LINES.TOTODILE) do
        for id, nm in pairs(Names) do if type(id) == "number" and nm:upper() == n then starterLine[#starterLine + 1] = id end end
    end
    Walker.LOW_HP = s.lowHp / 100
    Walker.CENTER_NEAR = s.centerNear
    Walker.HEALTHY = s.caveHealthy / 100
    Walker.CENTER_BEFORE_BADGE = s.centerBeforeBadge
    Walker.should_stop = hooks.should_stop
    Mart.RULES.stock = {{"POTION", s.potions, potions = true}, {"ANTIDOTE", s.antidotes}, {"GREAT_BALL", 20, optional = true},
        -- (and, where a shop sells them, a few Revives and Hyper Potions for
        -- the fights with no Center between - never a trip of their own)
        {"REVIVE", 3, optional = true}, {"HYPER_POTION", 3, optional = true}}
    Mart.RULES.floor = s.moneyFloor
    Mart.RULES.minBalls = s.minBalls
    Fighter.CATCH_HP = s.catchHp / 100
    require("data.nickname").ENABLED = s.streamNames == true
    Fighter.badgeTypes = Fighter.badge_types(State.read8(0xD857), State.read8(0xD858))
    Fighter.HEAL_HP = s.battleHeal / 100

    Teamer.setup(World, State, Walker, Team, Collection, PC, Names, print, starterLine)
    Team.specialists_open = function() return State.badges() >= 1 end
    Walker.setup(World, State, ButtonWait, Mem, print, Fighter, Bag, s.shop and Mart or nil, Collection.readSram and Teamer or nil)
    Walker.should_stop = hooks.should_stop
    Walker.on_encounter = hooks.on_encounter
    -- The game's own save, on screen, after every NEEDED shiny caught: the phase count going up asks for
    -- it, the next step between moves on the map does it. Not for a reset
    -- loop's keeper (the loop saved the game already), not in the Contest.
    -- (kept on hooks: one wrap, however often play runs)
    local gameSave = hooks._gameSave or {due = false, tries = 0}
    hooks._gameSave = gameSave
    if hooks.on_phase and not hooks._gameSaveWrapped then
        local inner = hooks.on_phase
        hooks.on_phase = function(n, total)
            if gameSave.secured and gameSave.total == total and type(n) == "number" and n > gameSave.secured and not AutocrystalSoftResetting then
                gameSave.due, gameSave.tries = true, 0
            end
            gameSave.secured, gameSave.total = n, total
            return inner(n, total)
        end
        hooks._gameSaveWrapped = true
    end
    Walker.on_walk = function()
        local savedGame = false
        -- (not while a script still runs - the battle's end, a call: the
        -- next step then; the line on the stream once per save - the test
        -- run, 2026-12-18, said it twice)
        if gameSave.due and not State.in_battle() and not State.script_running() then
            local C = package.loaded["data.contest"]
            if not (type(C) == "table" and C.running and C.running()) then
                gameSave.due = false
                if gameSave.tries == 0 then say("A needed shiny is in - saving the game.") end
                local okS, saved, why = pcall(require("data.soft_reset").save_game, {say = say})
                if okS and saved then
                    savedGame = true
                else
                    gameSave.tries = gameSave.tries + 1
                    say("(The game's save didn't go through: " .. tostring(okS and why or saved) .. ")")
                    if gameSave.tries < 3 then gameSave.due = true end
                end
            end
        end
        if hooks.on_walk then
            return hooks.on_walk(not gameSave.due and not State.in_battle() and not State.script_running(), savedGame)
        end
    end
    -- The result comes before on_shiny refreshes the overlay.
    Walker.on_catch_result = function(r)
        if r.shiny and r.outcome == "caught" and section and not r.phase then
            pcall(function()
                local owned = Collection.all()
                -- Still in the contest slot until judging, outside party and boxes.
                if r.contest then
                    owned[#owned + 1] = {species = r.species, level = r.level, shiny = true, fp = "contest", key = "contest"}
                end
                local plan = Goals.plan(section, owned, {allShiny = Collection.ALL_SHINY})
                r.phase = {caught = require("data.hunt").secured(plan), total = plan.total}
            end)
        end
        if hooks.on_catch_result then hooks.on_catch_result(r) end
    end
    -- (the healer - Milk Drink, Softboiled - outside battle: data/pc.lua)
    Walker.field_heal = function(share, o) return PC.field_heal(share, o) end
    Walker.healer_index = PC.healer_index
    -- (Cut, section 3: a party Pokemon knows CUT and the Hive Badge is set -
    -- then every plan may cut through Cut trees: walks, Centers, items, reach
    -- floods, the hunt's stand spots and pacing pairs - data/world.lua.
    -- "Want to use CUT?" answered through data/screen.lua's YES/NO helpers.)
    World.can_cut = Walker.cut_usable
    -- (Surf, section 5 on: the Fog Badge and a party Pokemon with SURF - every
    -- plan may then cross water, getting on with a "surf" move)
    World.can_surf = Walker.surf_usable
    -- (Whirlpool, section 8 on: the Glacier Badge and a WHIRLPOOL user)
    World.can_whirlpool = Walker.whirl_usable
    -- (Waterfall, the League section: the Rising Badge and a WATERFALL user)
    World.can_waterfall = Walker.falls_usable
    Walker.screen = require("data.screen")
    -- Who may faint rather than get a potion or an Antidote: only before the first badge, only with a Pokemon Center
    -- within SPARE_STEPS, never the starter, the catcher, the future catcher,
    -- the last specialist standing, or the last one able to fight.
    local SPARE_STEPS = 300
    local function spare(fp)
        local cur = Teamer.current
        if not fp or not cur or State.badges() > 0 then return false end
        for _, m in ipairs({cur.starter, cur.catcher, cur.prospect and cur.prospect.mon}) do
            if m and m.fp == fp then return false end
        end
        local party = Collection.party()
        local others, isSpec, otherSpec = 0, false, 0
        local specs = {}
        for _, m in ipairs(cur.specialists or {}) do specs[m.fp or ""] = true end
        for _, m in ipairs(party) do
            if m.fp ~= fp and not m.egg and m.hp > 0 then
                others = others + 1
                if specs[m.fp] then otherSpec = otherSpec + 1 end
            end
        end
        if specs[fp] then isSpec = true end
        if others == 0 or (isSpec and otherSpec == 0) then return false end
        local w = State.where()
        local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()})
        return c ~= nil and c.steps <= SPARE_STEPS
    end
    Fighter.spare = function(mon) return spare(mon and mon.fp) end
    Walker.spare_slot = function(k) local m = Collection.party()[k]; return m ~= nil and spare(m.fp) end
    -- Party members not on the team (a fresh catch, riding along till the
    -- next Center's PC): no Center trip for their HP or status. Everyone
    -- counts while there's no team picked yet.
    Walker.passengers = function()
        local cur = Teamer.current
        if not cur then return {} end
        local on = {}
        local function add(m) if m then on[PC.fingerprint(m)] = true end end
        add(cur.starter); add(cur.catcher); add(cur.weak); add(cur.healer); add(cur.hm); add(cur.trap); add(cur.headbutt)
        add(cur.prospect and cur.prospect.mon)
        for _, m in ipairs(cur.specialists or {}) do add(m) end
        for fp in pairs(Teamer.keep or {}) do on[fp] = true end
        if Teamer.front then on[Teamer.front] = true end
        local out = {}
        for k, m in ipairs(Collection.party()) do
            if not m.egg and not on[PC.fingerprint(m)] then out[k] = true end
        end
        return out
    end
    Story.setup(World, State, ButtonWait, Mem, Walker, battleData, print)
    -- Items lying about: picked up on
    -- arriving in a map, and a TM trip when the hunt rolls a new spot.
    local Items = require("data.items")
    Items.setup(World, State, Walker, Story, battleData, say)
    Items.mart = s.shop and Mart or nil     -- (the department stores' TMs: shopping on in the settings)
    Items.SKIP_FILE = dir .. "data/items_skipped.txt"
    Items.BOUGHT_FILE = dir .. "data/items_bought.txt"
    Walker.pickup = function(o) return Items.near({say = (o and o.say) or say, should_stop = o and o.should_stop}) end
    -- (and looked at ahead, for where a walk planned in the background comes
    -- into each map - so arriving there is no stand: data/walker.lua warm_walk)
    Walker.pickup_ahead = function(map, x, y) return Items.survey(map, x, y) end
    -- Fruit trees right beside the way, picked as it passes - never a detour, never logged; all sold at a Mart visit
    -- it makes anyway; the overlay's BERRIES COLLECTED (hooks.on_berries).
    local Berries = require("data.berries")
    do
        local ids = {}
        for id, n in pairs(battleData.items or {}) do ids[n] = id end
        Berries.setup(World, State, ids)
    end
    Berries.FILE = dir .. "data/play_berries.txt"
    Berries.load()
    Berries.on_change = hooks.on_berries
    if hooks.on_berries then pcall(hooks.on_berries, Berries.total) end
    Walker.berries = Berries
    Mart.RULES.sellAlong = Berries.fruits()
    -- Held items for the team's fighters: checked at each errand.
    local Held = require("data.held")
    Held.setup(battleData, State, require("data.moveset"), Bag, Names, say)
    Held.party = function() return Fighter.party_mons() end
    -- Vitamins and PP Ups used on the team
    local Boost = require("data.boost")
    Boost.setup(battleData, State, Bag, Names, say)
    Boost.roles = function()
        local out = {}
        for fp, role in pairs(Held.fighters() or {}) do out[fp] = role end
        local cur = Teamer.current
        if cur and cur.catcher and cur.catcher.fp then out[cur.catcher.fp] = "catcher" end
        return out
    end
    Boost.sleep_slot = function(i)
        local b = 0xDCDF + (i - 1) * 0x30
        for k = 1, 4 do
            local mv = battleData.moves[State.read8(b + 1 + k)]
            if mv and mv[2] == "EFFECT_SLEEP" then return k end
        end
    end
    -- TMs: kept for the Elite Four, unless one is a major upgrade for a
    -- fighter now - data/tms.lua.
    local Tms = require("data.tms")
    Tms.setup(battleData, State, require("data.moveset"), Bag, Names, say)
    Tms.party = function() return Fighter.party_mons() end
    Items.tms = Tms
    -- Fishing and Headbutt: the user bot's tested casts and Headbutts, as
    -- one-try routines the hunt calls.
    local Field = require("data.field_hunt")
    Field.setup(State, ButtonWait, Mem, Bag, print, World)
    local Bike = require("data.bike")
    Bike.setup(State, ButtonWait, Mem, World, say)
    Walker.bike = Bike
    -- The Pokemon March: on
    -- March days (Sun/Tue/Thu/Sat) Pokemon Music 07.5 doubles the walking
    -- encounters. Map changes and getting on the bike end it, so it's tuned
    -- only on the hunt's own map: after each pace there (Hunt.on_pace -
    -- nothing pressed when it's already on) and right after the hunt's bike
    -- mount there (bike first, then the radio). Never on Lullaby days;
    -- nothing pressed before the Radio Card (sections 1-2).
    local Radio = require("data.radio")
    Radio.setup(State, ButtonWait, Mem, say)
    -- (the walking spot's map const this round - Hunt.before_walk_hunt sets
    -- it; review, 2026-11-15: never tuned on the map the walk leaves from)
    local radioSpotMap = nil
    local function on_radio_map()
        if not radioSpotMap then return false end
        local m = World.map(State.where().map)
        return m ~= nil and m.const == radioSpotMap
    end
    local radioErrSaid = nil
    local function radio_march(o)
        local okR, errR = pcall(Radio.ensure, {say = (o and o.say) or say})
        -- (an error said once, not on every pace - review, 2026-11-15)
        if not okR and tostring(errR) ~= radioErrSaid then radioErrSaid = tostring(errR); say("(Radio: " .. tostring(errR) .. ")") end
    end
    -- (getting on sets the bike's music: re-tuned right after - only on the
    -- hunt's pacing walks (opts.bike == true, set on their own copy by
    -- Hunt.before_walk_hunt) and only on its spot's map; a travel ride gets
    -- no March: twice the battles on the way)
    Walker.after_bike_on = function(o)
        if o and o.bike == true and on_radio_map() then radio_march(o) end
    end
    -- (a section with Headbutt trees: sections.lua methods.headbutt - from
    -- the second on; the headbutter, a Slowpoke at Lv 34, or TM02 later)
    Tms.need_headbutt = function()
        return section ~= nil and section.methods ~= nil and section.methods.headbutt == true
    end
    -- (the headbutter: data/team.lua's job - its fp, in the party or the box)
    Tms.headbutter = function() local h = Teamer.current and Teamer.current.headbutt; return h and h.fp end
    -- (the HM slave: data/team.lua's hm role - Cut and the field HMs go to it
    -- only, never the starter; the story's {teachHm = "CUT"} - section 3)
    Tms.hm_slave = function() local h = Teamer.current and Teamer.current.hm; return h and h.fp end
    Team.hm_first = function() return (State.badges() or 0) >= 1 end
    -- (the testing switch: a regular one stands in as the HM slave until a
    -- real shiny can - never on the stream)
    Team.HM_STANDIN = Collection.ALL_SHINY == true
    -- (balls before each story step, when they're low and the money's there -
    -- data/joey.lua's restock; its setup only keeps references, so it's set
    -- up here already for the first story run - the replay test, 2026-11-15)
    -- (and the HM slave knows every field HM the bag has: a new HM slave -
    -- the team picked again at a Center - learns them anew. The stock-take
    -- run, 2026-12-13: Furret (Cut, Surf, Strength) went to the box for a
    -- plain Krabby, only Whirlpool was taught after, and Ice Path B1F's
    -- boulder "didn't move" - nobody knew Strength. Tms.teach_hm is a no-op
    -- when it knows it already, the HM isn't in the bag or the slave isn't
    -- in the party.)
    local KEEP_HMS = {"CUT", "SURF", "STRENGTH", "WHIRLPOOL"}
    Story.before_step = function(o)
        local J = require("data.joey")
        J.setup(State, World, Walker, Story, Mart, say)
        local stop = J.restock(o)
        if stop then return stop end
        for _, hm in ipairs(KEEP_HMS) do
            local okT, r = pcall(Tms.teach_hm, hm, o)
            if not okT then print("(HM check: " .. tostring(r) .. ")") end
        end
        return nil
    end
    -- Never a shiny it can't catch. Before every step of every
    -- walk that can meet a wild one (data/walker.lua M.supply):
    --   room: a catch always has a place - at M.ROOM_MARGIN free places
    --     (the party's and the current box's) a Pokemon Center first, whose
    --     PC visit changes boxes (data/teamer.lua BOX_MARGIN);
    --   balls: at least the reserve - the balls the hardest species still
    --     needed can take (Fighter.balls_for: a sleeping full-HP one caught
    --     but 1 in 1000 times) - a Mart first; the money for them kept back
    --     from the Potions (Mart.RULES.reserve). Not enough money: said once,
    --     and the bot goes on making it (the story's trainers, Joey, the
    --     section's money source) - tried again once the money's changed.
    M.RESERVE_MIN, M.RESERVE_MAX, M.ROOM_MARGIN = 15, 99, 1
    M.SUPPLY_RETRY = 15 * 60       -- seconds: a try that didn't help is tried again after this, whatever else
    M.RESERVE_KEEP = 30 * 60       -- seconds: how old a ball reserve a walk still goes by
    local reserveMemo, supplyMemo = {}, {}
    -- (the reserve: the hardest species still needed in this section and
    -- the next - a later section's shiny met early is caught too; review,
    -- 2026-11-16)
    local function ball_reserve(pacing, owned)
        local key = tostring(section and section.name) .. ":" .. (os.time() // 300)
        -- Keep the last complete estimate through a pace. The hunt
        -- refreshes it inside its moving planner at the next round.
        local name = section and section.name
        -- (a walk that asks takes the last estimate too, up to half an hour
        -- old: worked out here it stood the player ~0.2 s every 5 minutes;
        -- 2026-12-22. An old one only keeps back more balls, never fewer: a
        -- section's needed species only get less.)
        if reserveMemo.key == key or (reserveMemo.n and reserveMemo.section == name
            and (pacing or (not owned and os.time() - reserveMemo.at < M.RESERVE_KEEP))) then
            return reserveMemo.n, reserveMemo.sp
        end
        local n, hardest = M.RESERVE_MIN, nil
        local secs = {}
        if section then
            secs[1] = section
            for i, sec in ipairs(M._sections or {}) do
                if sec == section and M._sections[i + 1] then secs[2] = M._sections[i + 1] end
            end
        end
        owned = owned or (secs[1] and Collection.all())
        for _, sec in ipairs(secs) do
            local okP, plan = pcall(Goals.plan, sec, owned, {})
            if okP and plan then
                for _, e in ipairs(plan.catch or {}) do
                    if e.need > 0 then
                        local k = Fighter.balls_for(e.species)
                        if k > n then n, hardest = k, e.species end
                    end
                end
            end
        end
        n = math.min(n, M.RESERVE_MAX)
        reserveMemo = {key = key, section = name, n = n, sp = hardest, at = os.time()}
        Mart.RULES.reserve = n
        return n, hardest
    end
    M._ball_reserve = ball_reserve
    -- (only the balls the fighter throws: Poke, Great, Ultra - never the
    -- Master Ball, the special ones only now and then; review, 2026-11-16)
    local THROWN = {[5] = true, [4] = true, [2] = true}
    local function throwable()
        local by = State.balls()
        local n = 0
        for id, q in pairs(by or {}) do if THROWN[id] then n = n + q end end
        return n
    end
    M._throwable_balls = throwable
    -- (an extra catch - for an item, a regular one in testing - spends balls
    -- down to the reserve, or below it only by what the money buys back:
    -- the shiny's balls never go on a Paras; review, 2026-11-16)
    M.extra_reserve = function()
        local price = (Mart.ball_price and Mart.ball_price()) or 200
        local spare = math.max(0, State.money() - (Mart.RULES.floor or 0)) // math.max(1, price)
        return math.max(M.EXTRA_CATCH_MIN_BALLS, ball_reserve() - spare)
    end
    local function catch_room()
        local party = State.read8(0xDCD7)
        if party > 6 then return nil end
        local box = Collection.box_count and Collection.box_count()
        if not box then return nil end
        return (6 - party) + (20 - box), party, box
    end
    -- (balls can be bought: the starter's there and the Pokedex - before
    -- it, Cherrygrove's Mart sells none; review, 2026-11-16)
    local function balls_on_sale()
        if State.read8(0xDCD7) == 0 then return false end
        local f = World.data.flags and World.data.flags.EVENT_GAVE_MYSTERY_EGG_TO_ELM
        return f == nil or State.flag(f)
    end
    Mart.balls_on_sale = balls_on_sale
    local function due(what, key)
        local m = supplyMemo[what]
        return not (m and m.key == key and os.time() - m.at < M.SUPPLY_RETRY)
    end
    local function tried(what, key) supplyMemo[what] = {key = key, at = os.time()} end
    -- (the trip's own walk: none of the walk's limits or ways - its plan
    -- limit, the bike, Cut, the trainee's pacing - as for the Cut fetch;
    -- review, 2026-11-16)
    local function trip_opts(o)
        local t = {}
        for k, v in pairs(o or {}) do t[k] = v end
        t.done, t.max_plans, t.bike, t.cut, t.trainee, t.fight_wild = nil, nil, nil, nil, nil, nil
        return t
    end
    local function room_key()
        local _, party, box = catch_room()
        return Collection.current_box() .. ":" .. tostring(box) .. ":" .. tostring(party)
    end
    local function balls_key() return State.money() .. ":" .. throwable() end
    Walker.supply = {
        refresh = function(owned) ball_reserve(false, owned) end,
        -- what's short (and not tried from just this lately): "room", "balls" or nil
        short = function(pacing)
            local room = catch_room()
            if room and room <= M.ROOM_MARGIN and due("room", room_key()) then return "room" end
            if balls_on_sale() and throwable() < ball_reserve(pacing) and due("balls", balls_key()) then return "balls" end
            return nil
        end,
        -- -> stop (a serious walker reason) or nil, and true when it went
        -- somewhere (the walk plans again from there)
        fix = function(o, what, sayF)
            sayF = sayF or say
            local J = require("data.joey")
            J.setup(State, World, Walker, Story, Mart, say)
            if what == "room" then
                local room, _, box = catch_room()
                tried("room", room_key())
                sayF(string.format("Room for only %d more catch%s (box %d: %d of 20) - to a Pokemon Center first to change boxes, so a shiny on the way always has a place.",
                    room, room == 1 and "" or "es", Collection.current_box(), box or 0))
                local w = State.where()
                local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, State.flag_checker(World.data.flags))
                if not c then sayF("(No Pokemon Center in reach to change boxes.)"); return nil end
                local stop = Walker.heal_at(c, {}, trip_opts(o), sayF)
                return stop, true
            end
            -- balls
            local balls = throwable()
            local need, hardest = ball_reserve()
            local money = State.money()
            tried("balls", balls_key())
            -- (a trip worth its walk: the money - and what the bag sells for -
            -- buys at least a lot of them, or the whole gap to the reserve;
            -- not a walk for 1 ball after every trainer; review, 2026-11-16)
            local okW, want = pcall(Mart.wants)
            local q = 0
            if okW and want then
                local bid = Mart.ball_id and Mart.ball_id()
                for _, e in ipairs(want) do if e[1] == bid then q = q + (e[2] or 0) end end
            end
            local worth = math.min(Mart.RULES.minBalls or 10, need - balls)
            -- (no ball at all: any ball is worth the walk - with none, a shiny
            -- met on the way is lost; the stock-take run, 2026-12-04: 0 balls
            -- and $240 waited for $2,000 of Joey rematches, hunting on empty)
            if balls == 0 then worth = 1 end
            local who = hardest and Names[hardest] and (Names[hardest] .. " ") or ""
            if q < math.max(1, worth) then return nil end
            sayF(string.format("%d ball%s - under the %d a shiny %scan take: to a Mart first ($%d).",
                balls, balls == 1 and "" or "s", need, who, money))
            local stop = J._shop(trip_opts(o), sayF)
            return stop, true
        end,
    }
    -- TMs taught as soon as they help - not only between hunt rounds (the
    -- replay test, 2026-11-16: TMs sat in the bag through whole training,
    -- evolving and story stretches). Before a walk step (data/walker.lua
    -- M.tms), only when the TM pocket or a fighter's moves / level changed
    -- since the last look; a teaching that didn't go through (a phone call
    -- broke in) is tried again after M.TM_RETRY - never in a loop.
    M.TM_RETRY = 5 * 60
    local tmMemo = {}
    local function tm_key()
        local t = {}
        for n = 1, 57 do t[#t + 1] = State.read8(0xD859 + n - 1) end
        local roles = Held.fighters() or {}
        for _, m in ipairs(Fighter.party_mons() or {}) do
            if m.fp and roles[m.fp] then
                t[#t + 1] = tostring(m.fp) .. "/" .. tostring(m.level)
                for k = 1, 4 do local mv = m.moves and m.moves[k]; t[#t + 1] = mv and mv[1] or 0 end
            end
        end
        return table.concat(t, ",")
    end
    Walker.tms = function(sayF)
        local okK, key = pcall(tm_key)
        if not okK then return false end
        if tmMemo.key == key and not (tmMemo.failed and os.time() - tmMemo.at >= M.TM_RETRY) then return false end
        Tms.fighters = Held.fighters
        local okT, n, failed = pcall(Tms.teach, {say = sayF or say})
        if not okT then (sayF or say)("(TM teaching went wrong: " .. tostring(n) .. ")") end
        local okK2, key2 = pcall(tm_key)
        tmMemo = {key = okK2 and key2 or key, at = os.time(), failed = (not okT) or failed == true}
        return okT and (n or 0) > 0
    end
    -- Held items the same way. Before a walk step (data/walker.lua M.held), only when the bag's
    -- holdable items or a fighter changed since the last look; a give that
    -- didn't go through is tried again after M.HELD_RETRY.
    M.HELD_RETRY = 5 * 60
    local heldMemo = {}
    Walker.held = function(sayF)
        local okK, key = pcall(Held.key)
        if not okK or not key then return false end
        if heldMemo.key == key and not (heldMemo.failed and os.time() - heldMemo.at >= M.HELD_RETRY) then return false end
        local okH, n, failed = pcall(Held.equip, {say = sayF or say})
        if not okH then (sayF or say)("(Held items went wrong: " .. tostring(n) .. ")") end
        local okK2, key2 = pcall(Held.key)
        heldMemo = {key = (okK2 and key2) or key, at = os.time(), failed = (not okH) or failed == true}
        return okH and (n or 0) > 0
    end
    -- Vitamins and PP Ups the same way: used before the next walk step once
    -- one is in the bag (data/boost.lua), again after M.HELD_RETRY if one
    -- didn't go through
    local boostMemo = {}
    Walker.boost = function(sayF)
        local okK, key = pcall(Boost.key)
        if not okK or not key then return false end
        if boostMemo.key == key and not (boostMemo.failed and os.time() - boostMemo.at >= M.HELD_RETRY) then return false end
        local okB, n, failed = pcall(Boost.use_all, {say = sayF or say})
        if not okB then (sayF or say)("(Vitamins / PP Ups went wrong: " .. tostring(n) .. ")") end
        local okK2, key2 = pcall(Boost.key)
        boostMemo = {key = (okK2 and key2) or key, at = os.time(), failed = (not okB) or failed == true}
        -- (one used up is a free slot: items left for no room are tried again)
        if okB and (n or 0) > 0 then pcall(Items.room_made) end
        return okB and (n or 0) > 0
    end
    -- (and at a Mart's counter before it sells the berries along: a Berry
    -- picked up on a Center trip - no give on such a walk - is held, not
    -- sold; the replay test, 2026-12-01)
    Mart.before_sell = Walker.held
    Story.teach_hm = function(moveName, o)
        local ok, why = Tms.teach_hm(moveName, o)
        if ok or (why ~= "no HM slave yet" and why ~= "the HM slave isn't in the party") then return ok, why end
        local w = State.where()
        local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, State.flag_checker(World.data.flags))
        if not c then return false, why .. " - and no Pokemon Center to fetch it at" end
        ;(o.say or say)(string.format("(%s - to the %s for it.)", why:gsub("^%l", string.upper), Walker.center_name(c.key)))
        Walker.healing = true
        local okM, stop = pcall(Teamer.manage, c.key, o)
        Walker.healing = false
        if not okM then return false, "the PC visit went wrong: " .. tostring(stop) end
        if stop then return false, stop end
        return Tms.teach_hm(moveName, o)
    end
    -- (a field TM - Rock Smash, section 4: the story's {teachTm = "ROCK_SMASH"})
    Story.teach_tm = function(moveName, o) return Tms.teach_field_tm(moveName, o) end
    -- (the Elite Four: the party back up from the Pack between rooms - the
    -- story's {itemHeal = true})
    Story.item_heal = function(o) return Bag.heal_party(o) end
    -- (a story shopping stop - the Indigo Plateau before the Elite Four:
    -- the town's shop (data/mart.lua shop_of), the everyday stock plus
    -- `extra` ({{"FULL_RESTORE", 6}, ...} - bought there even if optional
    -- elsewhere), the junk sold first. true, or false and why.)
    Story.shop = function(town, extra, o)
        local shop = Mart.shop_of(town, World)
        if not shop then return false, "no shop in " .. tostring(town) end
        local rules = {}
        for k, v in pairs(Mart.RULES) do rules[k] = v end
        rules.stock = {}
        for _, r0 in ipairs(extra or {}) do rules.stock[#rules.stock + 1] = r0 end
        for _, r0 in ipairs(Mart.RULES.stock) do rules.stock[#rules.stock + 1] = r0 end
        local say = o and o.say or print
        say(string.format("Shopping at the %s before the fights ahead.", shop.name))
        for _, clerk in ipairs(shop.clerks) do
            local ok, why = Walker.go_talk(shop.key, clerk[1], clerk[2], o)
            if not ok then return false, why end
            Mart.buy({say = say, plan = function(have, money, sells) return Mart.plan(have, money, sells, rules) end})
        end
        return true
    end
    local STOPS = {shiny = true, whiteout = true, battle = true, trainer = true, data = true, stopped = true}
    Walker.cut_fetch = function(o)
        local ok, why = Story.teach_hm("CUT", o)
        if not ok and STOPS[why] then return why end
        if ok and Walker.cut_usable() then return true end
        return false, why or "Cut still can't be used"
    end
    local Moveset = require("data.moveset")
    local function keep_headbutt(mon)
        if not Tms.need_headbutt() then return nil end
        local hb = Tms.move_of(Tms.HEADBUTT_TM)
        local okP, party = pcall(Fighter.party_mons)
        if not okP then return nil end
        -- (the headbutter keeps it - and once it knows it, nobody else must:
        -- a fighter taught TM02 before keeps it only till then)
        local hbFp = Tms.headbutter()
        if hbFp then
            for _, m in ipairs(party) do
                if m.fp == hbFp then
                    for _, mv in ipairs(m.moves or {}) do
                        if mv[1] == hb then return mon.fp == hbFp and {[hb] = true} or nil end
                    end
                end
            end
        end
        for _, m in ipairs(party) do
            for _, mv in ipairs(m.moves or {}) do
                if mv[1] == hb then
                    -- (the first in the party who knows it is the team's Headbutt user)
                    if m.fp == mon.fp then return {[hb] = true} end
                    return nil
                end
            end
        end
        return nil
    end
    -- (Rock Smash, section 4 on - Shuckle in the rocks, and rocks in the way:
    -- the first in the party who knows it keeps it, as the Headbutt user does)
    local ROCK_SMASH = 249
    Moveset.keep_moves = function(mon)
        local k = keep_headbutt(mon)
        local okP, party = pcall(Fighter.party_mons)
        if okP and Tms.knows and Tms.knows("ROCK_SMASH", party) then
            for _, m in ipairs(party) do
                local has = false
                for _, mv in ipairs(m.moves or {}) do if mv[1] == ROCK_SMASH then has = true end end
                if has and not m.egg then
                    if m.fp == mon.fp then k = k or {}; k[ROCK_SMASH] = true end
                    break
                end
            end
        end
        return k
    end
    Held.fighters = function()
        local cur, out = Teamer.current, {}
        if cur and cur.starter and cur.starter.fp then out[cur.starter.fp] = "starter" end
        for _, m in ipairs(cur and cur.specialists or {}) do if m.fp then out[m.fp] = "specialist" end end
        return out
    end
    -- Held items worth catching a regular one for: data/item_farm.lua
    -- decides at the battle menu (its sale value against the balls, or a
    -- fighter it would help), the item is taken at the next Pokemon Center
    -- and the Pokemon released there; the Mart sells it.
    local ItemFarm = require("data.item_farm")
    ItemFarm.setup(State, ButtonWait, Mem, Bag, PC, print, battleData)
    -- (sold at every Mart visit - items only worth money)
    Mart.RULES.sell = {BIG_MUSHROOM = true, TINYMUSHROOM = true, NUGGET = true, PEARL = true, BIG_PEARL = true,
        STARDUST = true, STAR_PIECE = true,
        -- (items the bot never uses, sold so the bag has room - it left Full
        -- Restores and a Max Revive on the floor, 2026-12-06: X items, Repels,
        -- Escape Ropes, the Poke Doll, the leaves, mail)
        X_ATTACK = true, X_DEFEND = true, X_SPEED = true, X_SPECIAL = true, X_ACCURACY = true, GUARD_SPEC = true,
        DIRE_HIT = true, REPEL = true, SUPER_REPEL = true, MAX_REPEL = true, ESCAPE_ROPE = true, POKE_DOLL = true,
        SILVER_LEAF = true, GOLD_LEAF = true, FLOWER_MAIL = true, SURF_MAIL = true, LITEBLUEMAIL = true,
        PORTRAITMAIL = true, LOVELY_MAIL = true, EON_MAIL = true, MORPH_MAIL = true, BLUESKY_MAIL = true,
        MUSIC_MAIL = true, MIRAGE_MAIL = true}
    local PARAS_ITEMS = {BIG_MUSHROOM = true, TINYMUSHROOM = true}
    Items.junk = Mart.junk      -- (never-used items take no last slot)
    Mart.RULES.waiting = function() return Items.waiting() end   -- (better ones on the ground: kept kinds sold for them)
    Mart.on_sold = function(each)
        pcall(Items.room_made)
        if not hooks.on_money then return end
        local n = 0
        for _, s in ipairs(each or {}) do if PARAS_ITEMS[s.name] then n = n + (s.money or 0) end end
        if n > 0 then pcall(hooks.on_money, "paras", n) end
    end
    -- (the wild one at the battle menu: its DVs - wEnemyMonDVs D20C/D20D - to
    -- find exactly that one again after the catch; review, 2026-11-14)
    local lastWildDVs = nil
    Walker.item_catch = function(sp, item, lv)
        -- (the setting off: no held-item catches at all)
        if s.itemCatch == false then return false, "the setting is off" end
        lastWildDVs = {State.read8(0xD20C), State.read8(0xD20D)}
        local balls = 0
        for _, n in pairs((Fighter.balls_bag())) do balls = balls + n end
        local box = Collection.box(Collection.current_box())
        local roles = Held.fighters()
        local mons = {}
        local okP, party = pcall(Held.party)
        for i, m in ipairs(okP and party or {}) do
            if m.fp and roles[m.fp] and not m.egg then mons[#mons + 1] = {i = i, mon = m, role = roles[m.fp], holds = m.item or 0} end
        end
        local _, bagItems = Bag.items()
        -- (balls kept back for shinies, as the testing catches keep them; a
        -- box slot spare for the swap at the PC; room in the Items pocket)
        -- (an item that pays for the balls it costs - a Big Mushroom, ~12
        -- balls - is the money source: down to the usual few; else the
        -- shiny reserve stays - M.extra_reserve; review, 2026-11-16)
        local bp = (Mart.ball_price and Mart.ball_price()) or 200
        local pr = battleData.prices and battleData.prices[item]
        local paysFor = pr and pr[1] and (pr[1] // 2) // math.max(1, bp) or 0
        local keep = paysFor >= 2 * (ItemFarm.EXPECTED_BALLS or 3) and M.EXTRA_CATCH_MIN_BALLS or M.extra_reserve()
        return ItemFarm.decide(sp, item, lv, {ballsLeft = balls, reserve = keep,
            roomFor = #Collection.party() < 6 or not box or #box <= 18, itemRoom = ItemFarm.room_for(item),
            held = Held, mons = mons, bagItems = bagItems, names = Names})
    end
    -- (caught: the item's taken at the next Pokemon Center. Kept in a file
    -- too - data/items_pending.txt, a runtime file, never committed - so a
    -- restart before the Center doesn't leave it in the box for good)
    -- (s.itemsPendingFile: the replay tests' own per run - every run shares
    -- one copy of the bot; never set by the launcher)
    local PENDING_FILE = s.itemsPendingFile or (dir .. "data/items_pending.txt")
    local pendingItems = {}
    do
        local f = io.open(PENDING_FILE, "r")
        if f then
            for line in f:lines() do
                local sp, it, a, b2 = line:match("^(%d+)|(%d+)|(%d+)|(%d+)$")
                if sp then pendingItems[#pendingItems + 1] = {species = tonumber(sp), item = tonumber(it), dvs = {tonumber(a), tonumber(b2)}} end
            end
            f:close()
        end
    end
    local function save_pending()
        local f = io.open(PENDING_FILE, "w")
        if not f then return end
        for _, p in ipairs(pendingItems) do
            f:write(string.format("%d|%d|%d|%d\n", p.species, p.item, p.dvs and p.dvs[1] or 0, p.dvs and p.dvs[2] or 0))
        end
        f:close()
    end
    Walker.on_item_catch = function(sp, item, lv)
        pendingItems[#pendingItems + 1] = {species = sp, item = item, level = lv, dvs = lastWildDVs}
        save_pending()
    end
    -- (the Center's PC tiles - as data/teamer.lua walks there)
    local function to_pc(centerKey, opts)
        local m = World.map(centerKey)
        local spots = {}
        for y = 0, m.h * 2 - 1 do for x = 0, m.w * 2 - 1 do
            if World.coll(centerKey, x, y) == PC.PC_TILE then
                for _, sp in ipairs(World.talk_spots(centerKey, x, y)) do spots[#spots + 1] = sp end
            end
        end end
        if #spots == 0 then return false, "no PC here" end
        return Walker.go({map = centerKey, tiles = spots}, opts)
    end
    -- (never a team member - the starter, catchers, specialists, any job)
    local function on_team(m)
        local cur = Teamer.current
        if not cur then return false end
        local fp = PC.fingerprint(m)
        for _, r in ipairs({cur.starter, cur.catcher, cur.weak, cur.healer, cur.hm, cur.trap, cur.headbutt, cur.prospect and cur.prospect.mon}) do
            if r and PC.fingerprint(r) == fp then return true end
        end
        for _, r in ipairs(cur.specialists or {}) do if PC.fingerprint(r) == fp then return true end end
        return false
    end
    local itemTriedAt, ITEM_RETRY = {}, 300
    local function item_jobs(centerKey, opts)
        if #pendingItems == 0 then return end
        local sayI = opts.say or say
        local keep = {}
        for _, p in ipairs(pendingItems) do
            -- (exactly the one caught: species and DVs - its item may be
            -- gone already if a release failed after the TAKE; newest first)
            local function find(list)
                list = list or {}
                for i = #list, 1, -1 do
                    local m = list[i]
                    if not m.egg and m.species == p.species and m.dvs and p.dvs and m.dvs[1] == p.dvs[1] and m.dvs[2] == p.dvs[2]
                        and not on_team(m) then return m end
                end
            end
            local mon = find(Collection.party())
            local handled = false
            -- (the one put in the box to make room: back once the caught one
            -- is released - Kingler, the HM slave, sat in the box through
            -- the Mart walk and Fuchsia's Mart is behind a Cut tree: "no way
            -- there" each visit; the Gold run, 2026-12-17)
            local putBack = nil
            if not mon then
                -- (the party was full: it's in a box - the current one, or
                -- any other after the team's own box changes (it was
                -- forgotten there, item and all - the s3 replays,
                -- 2026-11-16); out it comes)
                local cur = Collection.current_box()
                local bm, src = find(Collection.box(cur)), cur
                if not bm then
                    for b = 1, 14 do
                        if b ~= cur then
                            local okB, list = pcall(Collection.box, b)
                            local m = okB and find(list)
                            if m then bm, src = m, b; break end
                        end
                    end
                end
                local fpKey = bm and tostring(PC.fingerprint(bm))
                if bm and itemTriedAt[fpKey] and os.time() - itemTriedAt[fpKey] < ITEM_RETRY then
                    -- (refused this visit already - the Teamer's PC visit
                    -- right after doesn't spend the same tries again)
                    keep[#keep + 1] = p
                    handled = true
                elseif bm then
                    local jobs, party = {}, Collection.party()
                    local okC, counts = pcall(Teamer.box_counts)
                    counts = okC and counts or {}
                    counts[cur] = Collection.box_count() or counts[cur]
                    local at, blocked = cur, nil
                    -- (a full party: one goes in the box for it - one the team
                    -- doesn't use, else the last; the team's own PC moves
                    -- after put everything back. Its box full too: to a box
                    -- with room first - the game takes neither way then)
                    if #party >= 6 then
                        local out
                        for k = #party, 1, -1 do
                            local m = party[k]
                            if not m.egg and not on_team(m) then out = m; break end
                        end
                        out = out or party[#party]
                        if not out or out.egg then
                            blocked = "the party is full"
                        else
                            local dep = {op = "deposit", fp = PC.fingerprint(out), id = PC.ident(out), name = Names[out.species]}
                            if (counts[at] or Teamer.BOX_SIZE) >= Teamer.BOX_SIZE then
                                local room
                                for b = 1, 14 do if b ~= at and counts[b] and counts[b] < Teamer.BOX_SIZE - Teamer.BOX_MARGIN then room = b; break end end
                                if not room then for b = 1, 14 do if b ~= at and counts[b] and counts[b] < Teamer.BOX_SIZE then room = b; break end end end
                                if room then
                                    jobs[#jobs + 1] = {op = "box", box = room, name = "box " .. room, why = "box " .. at .. " is full - room for " .. tostring(dep.name)}
                                    at = room
                                else
                                    blocked = "the party and every box are full"
                                end
                            end
                            if not blocked then jobs[#jobs + 1] = dep; putBack = {dep = dep, box = at} end
                        end
                    end
                    if blocked then
                        sayI(string.format("(The %s with the %s waits in box %d: %s.)", Names[p.species] or "?", ItemFarm.item_name(p.item), src, blocked))
                        keep[#keep + 1] = p
                        handled = true
                    else
                        if src ~= at then
                            jobs[#jobs + 1] = {op = "box", box = src, name = "box " .. src, why = "to take out the " .. (Names[bm.species] or "?")}
                        end
                        jobs[#jobs + 1] = {op = "withdraw", fp = PC.fingerprint(bm), id = PC.ident(bm), name = Names[bm.species]}
                        if to_pc(centerKey, opts) then PC.use_pc(jobs, {say = sayI}) end
                        mon = find(Collection.party())
                        if not mon then
                            itemTriedAt[fpKey] = os.time()
                            sayI(string.format("(Couldn't get the %s with the %s out of the PC - next time.)", Names[p.species] or "?", ItemFarm.item_name(p.item)))
                            keep[#keep + 1] = p
                            handled = true
                        end
                    end
                end
            end
            if mon then
                handled = true
                local okT, why = true, "nothing to take"
                if (mon.item or 0) ~= 0 then okT, why = ItemFarm.take_item(PC.fingerprint(mon), {say = sayI, names = Names}) end
                local released = false
                if okT and to_pc(centerKey, opts) then
                    PC.use_pc({{op = "release", fp = PC.fingerprint(mon), id = PC.ident(mon), name = Names[mon.species], from = "party"}}, {say = sayI})
                    released = find(Collection.party()) == nil
                end
                if released and putBack and to_pc(centerKey, opts) then
                    local back = {}
                    if putBack.box ~= Collection.current_box() then
                        back[#back + 1] = {op = "box", box = putBack.box, name = "box " .. putBack.box, why = "to take " .. tostring(putBack.dep.name) .. " back out"}
                    end
                    back[#back + 1] = {op = "withdraw", fp = putBack.dep.fp, id = putBack.dep.id, name = putBack.dep.name}
                    PC.use_pc(back, {say = sayI})
                end
                if not released then
                    sayI(string.format("(The %s caught for its %s stays for now: %s.)", Names[p.species] or "?", ItemFarm.item_name(p.item), tostring(okT and "not released yet" or why)))
                    keep[#keep + 1] = p
                end
            end
            if not handled then
                sayI(string.format("(The %s caught for its %s isn't in the party or any box any more - forgetting it.)", Names[p.species] or "?", ItemFarm.item_name(p.item)))
            end
        end
        pendingItems = keep
        save_pending()
    end
    -- (before the Mart, so it sells the item that same visit - and again at
    -- any other PC visit, the Teamer's)
    Walker.before_shop = function(centerKey, opts) return item_jobs(centerKey, opts or {}) end
    local teamerManage = Teamer.manage
    Teamer.manage = function(centerKey, opts)
        local okI, err = pcall(item_jobs, centerKey, opts or {})
        if not okI then say("(Taking a caught Pokemon's item went wrong: " .. tostring(err) .. ")") end
        return teamerManage(centerKey, opts)
    end
    Story.use_team(Teamer, PC, Collection, Names)
    -- One-time gifts soft-reset for a shiny. The
    -- testing switch takes the first one. The reset count is kept in
    -- data/softreset_count.txt (a runtime file - never committed) so a
    -- restart carries on counting.
    local SoftReset = require("data.soft_reset")
    SoftReset.setup(State, Story, ButtonWait, Mem, World, Names, say)
    local SR_FILE = dir .. "data/softreset_count.txt"
    local function sr_counts()
        local t = {}
        local f = io.open(SR_FILE, "r")
        if f then for line in f:lines() do local k, n = line:match("^(%w+)=(%d+)$"); if k then t[k] = tonumber(n) end end; f:close() end
        return t
    end
    Story.soft_reset = SoftReset
    -- (the statics - the Sudowoodo, section 4: the walker's shiny check and
    -- catch, and what's owned to tell a catch)
    SoftReset.walker = Walker
    SoftReset.collection_all = function() return Collection.all() end
    -- (the catcher in front before the static's save - every reset then
    -- starts with Sleep Powder, not a switch turn the Electrodes used to
    -- blow themselves up in, 2026-12-06)
    SoftReset.catcher_fp = function()
        local j = Fighter.jobs and Fighter.jobs.catcher
        if j then return j end
        local c = Teamer.current and Teamer.current.catcher
        return c and c.fp or nil
    end
    SoftReset.order_party = function(fp, say) return PC.order_party({fp}, {say = say}) end
    SoftReset.show_off = function(slot, o) return PC.show_off(slot, o) end
    SoftReset.on_encounter = hooks.on_encounter
    SoftReset.on_catch_result = hooks.on_catch_result
    -- (Snorlax wakes only to the Poke Flute station - tuned before each
    -- try, Kanto 2026-12-07)
    SoftReset.before = SoftReset.before or {}
    SoftReset.before.flute = function(say) return Radio.flute(say) end
    -- The Goldenrod Game Corner (data/game_corner.lua, section 3): coins
    -- bought at the clerk, never the slots; its
    -- prizes soft-reset for a shiny through SoftReset's "prize" kind; its TMs only when a big upgrade for a specialist.
    local GameCorner = require("data.game_corner")
    GameCorner.setup(State, Story, ButtonWait, Mem, World, Walker, say)
    GameCorner.mart = Mart          -- (the coins keep Mart.RULES.floor)
    GameCorner.tms = Tms
    GameCorner.specialists = function() return Teamer.current and Teamer.current.specialists or {} end
    SoftReset.game_corner = GameCorner
    -- The Ilex Forest Farfetch'd (data/farfetchd.lua, section 3): herded home
    -- for HM01 Cut (its own B-through-the-text talk - the tested path).
    local Farfetchd = require("data.farfetchd")
    Farfetchd.setup(State, World, Walker, ButtonWait, say)
    Story.farfetchd = function(o) return Farfetchd.run(o) end
    Story.gift_opts = function(name)
        local counts = sr_counts()
        return {acceptAny = Collection.ALL_SHINY, should_stop = hooks.should_stop, start = counts[name] or 0,
            on_reset = function(n)
                local t = sr_counts()
                t[name] = n
                local f = io.open(SR_FILE, "w")
                if f then for k, v in pairs(t) do f:write(k, "=", v, "\n") end; f:close() end
            end,
            -- (a Game Corner prize with a full party: one slot freed at the
            -- nearest Center's PC first - Teamer.free; soft_reset asks only
            -- once the money and the Coin Case are there)
            make_room = function(n)
                local w = State.where()
                local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()}, State.flag_checker(World.data.flags))
                if not c then return false, "no Pokemon Center to walk to" end
                Teamer.free = n
                -- (the walk's own options once set - a shiny on the way is
                -- caught as on any walk; review, 2026-11-15)
                local okH, stop = pcall(Walker.heal_at, c, {}, M._walkOpts or {say = say}, say)
                Teamer.free = nil
                if not okH then error(stop, 0) end
                if stop then return false, stop end
                if #Collection.party() > 6 - n then return false, "still a full party" end
                return true
            end}
    end
    Story.bigFights = dofile(dir .. "data/big_fights.lua")
    Story.MARGIN = s.trainMargin
    M.answers_for_starter(Story.ANSWERS, s.starter)
    local steps = M.steps_for_starter(M.for_game(dofile(dir .. "data/story_steps.lua"), M.GAME), s.starter)

    local snap = State.snapshot()
    local here = World.map(snap.map)
    say(string.format("Walker build %s. I'm on %s at %d,%d; %d badges, $%d.", tostring(Walker.BUILD),
        here and here.name or snap.map, snap.x, snap.y, snap.badges, snap.money))
    if not here then return false, "map", "This map isn't in the data - stopped." end
    local done = 0
    for _, st in ipairs(steps) do if st.done ~= nil and not st.testOnly and Story.is_done(st) then done = done + 1 end end
    say(string.format("Story so far: %d of the %d checkpoints done. Starter %s; %s.", done, #steps, cap(s.starter),
        Team.SHINY_ONLY and "stream mode - only shinies fill the team, but for the catcher, second catcher and trapper (regular until a shiny can)"
            or "testing mode - regular Pokemon count as shiny"))
    if Collection.readSram then
        Teamer.current = Team.pick(Collection.for_team(starterLine))
        say("Team as of now: " .. table.concat(Teamer.current.why, " | ") .. ".")
    end
    -- The section's goals (a living dex: data/goals.lua).
    package.loaded["data.goals"] = nil
    Goals = require("data.goals")
    -- (a test run's cap on the forms per section: data/goals.lua M.TEST_FORMS)
    Goals.TEST_FORMS = Collection.ALL_SHINY and tonumber(s.testForms) or nil
    Goals.reserved = function()
        local cur, out = Teamer.current, {}
        if cur and cur.weak and cur.weak.fp then out[cur.weak.fp] = true end
        return out
    end
    Goals.prefer_evolve = function()
        local cur = Teamer.current
        if cur and cur.headbutt and cur.headbutt.fp then return {[cur.headbutt.fp] = true} end
        return {}
    end
    Goals.setup(battleData, Names)
    Goals.flag = function(f) local n = World.data.flags[f]; return n ~= nil and State.flag(n) end
    Goals.read8 = function(a) return State.read8(a) end
    -- Fishing and Headbutt: what the bot has now.
    -- The best rod in the Key Items (wNumKeyItems D8BC, wKeyItems D8BD:
    -- OLD_ROD $3A, GOOD_ROD $3B, SUPER_ROD $3D).
    Goals.rod = function()
        local n, have = math.min(State.read8(0xD8BC), 25), {}
        for i = 0, n - 1 do have[State.read8(0xD8BD + i)] = true end
        return (have[0x3D] and "super") or (have[0x3B] and "good") or (have[0x3A] and "old") or nil
    end
    -- (the trainer ID, wPlayerID D47B-D47C: which trees are rare - GetTreeScore)
    local function trainer_id() return State.read8(0xD47B) * 256 + State.read8(0xD47C) end
    -- (where water and trees can be walked to: data/world.lua - a flood of
    -- the map, so once a minute per map)
    local fieldMemo, fieldMin = {}, nil
    local function field_access(mp, what)
        local key
        for kk, m in pairs(World.data.maps) do if m.const == mp then key = kk end end
        local flag = State.flag_checker(World.data.flags)
        -- (reached from home and from where we stand - a story scene's
        -- flags that the map data reads differently don't cut it off)
        local w = State.where()
        local fo = {from = {{map = World.key_of(World.HOME.name), x = World.HOME.x, y = World.HOME.y}, {map = w.map, x = w.x, y = w.y}}}
        local v = false
        if key and what == "water" then
            v = battleData.fish_maps ~= nil and battleData.fish_maps[mp] ~= nil and (World.water_count(key, flag, fo) or 0) > 0
        elseif key then
            v = World.tree_kinds(key, flag, trainer_id(), fo) or false
        end
        return v
    end
    local function field_info(mp, what)
        local minute = os.time() // 60
        if fieldMin ~= minute then fieldMemo, fieldMin = {}, minute end
        local k = mp .. "|" .. what
        if fieldMemo[k] == nil then
            fieldMemo[k] = field_access(mp, what)
        end
        return fieldMemo[k]
    end
    Goals.has_water = function(mp) return field_info(mp, "water") == true end
    Goals.trees = function(mp) local v = field_info(mp, "trees"); return type(v) == "table" and v or nil end
    -- (someone owned knows Headbutt - the headbutter at 34, or a TM: in the
    -- party, or in the box - a tree spot then brings the headbutter out at
    -- a Center first, Hunt.on_spot)
    local HEADBUTT = nil
    for id, mv in pairs(battleData.moves) do if mv[1] == "HEADBUTT" then HEADBUTT = id end end
    -- (in the party, or the team's headbutter wherever it is - what a Center
    -- visit can bring out; a boxed Pokemon that isn't the headbutter can't
    -- be - review, 2026-11-14)
    Goals.can_headbutt = function()
        local hb = Teamer.current and Teamer.current.headbutt
        local okA, all = pcall(Collection.all)
        for _, m in ipairs(okA and all or {}) do
            if not m.egg and (m.where == "party" or (hb and m.fp == hb.fp)) then
                for _, mv in ipairs(m.moves or {}) do if mv == HEADBUTT then return true end end
            end
        end
        return false
    end
    -- Rock Smash (section 4 on): someone in the party knows it, and how many
    -- smashable rocks a map has (data/world.lua - each back on a map load)
    local ROCK_SMASH_ID = 249
    Goals.can_smash = function()
        local okA, all = pcall(Collection.all)
        for _, m in ipairs(okA and all or {}) do
            if not m.egg and m.where == "party" then
                for _, mv in ipairs(m.moves or {}) do if mv == ROCK_SMASH_ID then return true end end
            end
        end
        return false
    end
    -- (gone for good: the TM taken, not in the bag, nobody owned - party
    -- or box - knows it; Goals.smash_ever)
    Goals.smash_ever = function()
        local n = World.data.flags and World.data.flags.EVENT_GOT_TM08_ROCK_SMASH
        if not n or not State.flag(n) then return true end
        if State.read8(0xD859 + 8 - 1) ~= 0 then return true end
        local okA, all = pcall(Collection.all)
        if not okA then return true end
        for _, m in ipairs(all or {}) do
            if not m.egg then
                for _, mv in ipairs(m.moves or {}) do if mv == ROCK_SMASH_ID then return true end end
            end
        end
        return false
    end
    Goals.can_surf = function() return Walker.surf_usable() end
    Goals.rocks = function(mp)
        for kk, m in pairs(World.data.maps) do if m.const == mp then return World.rock_count(kk) end end
        return 0
    end
    -- (the callers' swarms on today: Ralph's Qwilfish, Route 32 - wDailyFlags1
    -- DC1E bit 2; Anthony's Dunsparce, Dark Cave, and Arnie's Yanma, Route 35 -
    -- wSwarmFlags DC20 bits 2/3 (SWARMFLAGS_DUNSPARCE/YANMA_SWARM_F); all
    -- cleared at the daily reset - data/callers.lua's TRAINERS[id].swarm)
    local SwarmCallers = require("data.callers").TRAINERS
    local function swarm_caller(mp)
        for id, t in pairs(SwarmCallers) do if t.swarm and t.swarm.map == mp then return id, t end end
        return nil
    end
    local function const_name(c)
        for _, m in pairs(World.data.maps) do if m.const == c then return m.name end end
        return c
    end
    local swarmWas = {}
    Goals.swarm = function(mp)
        local _, t = swarm_caller(mp)
        if not t then return false end
        local on = (State.read8(t.swarm.flag[1]) & t.swarm.flag[2]) ~= 0
        if on ~= (swarmWas[mp] or false) then
            if on then say(string.format("%s's %s swarm is on today on %s (his call) - the hunt goes there first while a %s is still needed.",
                t.name, t.swarm.name, const_name(mp), t.swarm.name))
            elseif swarmWas[mp] then say(string.format("%s's %s swarm is over (the day changed).", t.name, t.swarm.name)) end
            swarmWas[mp] = on
        end
        return on
    end
    -- (it can come at all: its caller in wPhoneList DC7C, 10 slots)
    Goals.swarm_possible = function(mp)
        local id = swarm_caller(mp)
        if not id then return false end
        for i = 0, 9 do if State.read8(0xDC7C + i) == id then return true end end
        return false
    end
    M._trainer_id = trainer_id
    local sections = M.for_game(dofile(dir .. "data/sections.lua"), M.game())
    section = Goals.current(sections, function(f) local n = World.data.flags[f]; return n ~= nil and State.flag(n) end)
    M._sections = sections          -- (Tms.need_headbutt: which section this is)
    Walker.shiny_wanted = function(sp)
        local okN, need = pcall(Goals.shiny_needed, M._sections or {section}, Collection.all(), sp, {allShiny = Collection.ALL_SHINY})
        if not okN then return true end
        return need
    end
    -- (the earlier sections' living-dex copies stay as they are in later
    -- sections too: their keepers, merged into each plan by data/goals.lua -
    -- once a minute, the plan is asked often)
    local priorMemo = {}
    Goals.prior_keepers = function(sec, opts)
        local k = tostring(sec) .. ":" .. tostring(opts and opts.allShiny) .. ":" .. (os.time() // 60)
        if priorMemo.k == k then return priorMemo.v end
        local out = {}
        for _, prev in ipairs(sections) do
            if prev == sec then break end
            local p = Goals.plan(prev, Collection.all(), {allShiny = opts and opts.allShiny})
            for fp, t in pairs(p.keepers or {}) do
                if t == true or out[fp] == true then out[fp] = true
                else
                    out[fp] = out[fp] or {}
                    for sp, n in pairs(t) do out[fp][sp] = math.max(out[fp][sp] or 0, n) end
                end
            end
        end
        priorMemo = {k = k, v = out}
        return out
    end
    -- The section's own setup - at the start, and again when a gym leader
    -- is beaten and the next section begins (its plan, the overlay, the
    -- keepers that never evolve).
    local function section_setup()
        local plan = Goals.plan(section, Collection.all(), {})
        for _, l in ipairs(Goals.describe(section, plan)) do say(l) end
        -- (the overlay from the start, story steps too: icons, phase count)
        require("data.hunt").tell_overlay(plan, hooks)
        -- (the money line: this section's source - sections.lua money)
        if hooks.on_money_source then pcall(hooks.on_money_source, section.money) end
        if OverlayFeed and OverlayFeed.set_rare_area then
            local keys, want = {}, {}
            for _, c in ipairs(section.maps or {}) do want[c] = true end
            for k, m in pairs(World.data.maps) do if want[m.const] then keys[#keys + 1] = k end end
            pcall(OverlayFeed.set_rare_area, keys, section.methods == nil or section.methods.surf == true)
        end
        Fighter.no_evolve = plan.keepers     -- (the keepers never evolve - from the first battle on)
    end
    local function section_index()
        for i, sec in ipairs(sections) do if sec == section then return i end end
        return 0
    end
    -- The story's steps for the current section: its own (step.section, 1
    -- if none) - before the hunt, or the gym leader's (leader) after it.
    local function section_steps(leader)
        local k, out = section_index(), {}
        for _, st in ipairs(steps) do
            if (st.section or 1) == k and (st.leader == true) == (leader == true) then out[#out + 1] = st end
        end
        return out
    end
    if section and Collection.readSram then
        section_setup()
        -- (how many copies of a fingerprint and species are owned: of twins
        -- one may evolve - Goals.stays)
        Fighter.copies = function(fp, species)
            local n = 0
            for _, m in ipairs(Collection.all()) do if m.fp == fp and m.species == species then n = n + 1 end end
            return n
        end
        -- (the party and the current box full: no ball is thrown - the game
        -- refuses it; the replay test, 2026-11-15)
        Fighter.box_full = function()
            local box = Collection.box and Collection.current_box and Collection.box(Collection.current_box())
            return #Collection.party() >= 6 and box ~= nil and #box >= 20
        end
        if Collection.ALL_SHINY then say("(Testing switch on: regular Pokemon count as shiny and the hunt catches a regular one of each species still needed. The team's rules stay: specialists are real shinies only; a regular HM slave stands in until a real shiny one.)") end
    end

    local fights, runs = 0, 0
    local lastMapSaid = nil
    local f0 = emu.framecount()
    local walkOpts = {say = say, on_targets = hooks.on_targets, on_next = hooks.on_next, on_done = hooks.on_done, on_phase = hooks.on_phase, on_needed = hooks.on_needed, on_dex = hooks.on_dex, on_stage = hooks.on_stage, shinyOnly = Team.SHINY_ONLY, catch = s.catch, should_stop = hooks.should_stop,
        count_owned = function()
            local count = Collection.catch_counts()
            if count then return count end
            return #Collection.party() + #(Collection.box(Collection.current_box()) or {})
        end,
        -- (the testing switch: regular ones caught the shiny way - sleep,
        -- safe weakening, then balls - so the whole catch can be watched)
        shinyRoutine = Collection.ALL_SHINY,
        -- (a shiny caught outside the hunt - the evolving, the story steps:
        -- the overlay's icons and phase count at once; the hunt does its own)
        on_shiny = function(_, _, caught, huntOverlay)
            if huntOverlay or not (caught and section) then return end
            -- (counted as the hunt counts them - the testing switch's
            -- regular catches too, else the overlay fell back to "nothing
            -- caught" after one; review, 2026-11-14)
            local okP, p = pcall(Goals.plan, section, Collection.all(), {allShiny = Collection.ALL_SHINY})
            if okP and p then pcall(require("data.hunt").tell_overlay, p, hooks) end
        end,
        on_fight_over = function(trainer)
            fights = fights + 1
            local hp = State.party_hp()
            say(string.format("Won the %s battle. Party HP %s, lead Lv %d.", trainer and "trainer" or "wild",
                hp and (math.floor(hp * 100) .. "%") or "?", Story.lead_level()))
        end,
        -- (only when the map really changes - not at every pace in the grass)
        on_map = function(key)
            if key == lastMapSaid then return end
            lastMapSaid = key
            say("Now on " .. World.map(key).name .. ".")
        end,
        on_battle_over = function(species, level)
            runs = runs + 1
            say(string.format("Ran from a wild %s (Lv %d).", Names[species] or ("#" .. species), level))
        end}
    M._walkOpts = walkOpts          -- (the Game Corner's make_room walk - set up earlier)

    if Collection.ALL_SHINY then
        Walker.extra_catch = function(sp)
            if not section then return false end
            -- (a few kept back: the story's own catches - the aide's 5 balls
            -- for the catcher Caterpie - and the hunt come first)
            local balls = 0
            for _, n in pairs((Fighter.balls_bag())) do balls = balls + n end
            if balls < M.EXTRA_CATCH_MIN_BALLS then return false end
            if #Collection.party() >= 6 then
                local cur = Collection.box(Collection.current_box())
                if not cur or #cur >= 20 then return false end
            end
            local okP, p = pcall(Goals.plan, section, Collection.all(), {allShiny = true})
            if not (okP and p) then return false end
            for _, c in ipairs(p.catch) do if c.species == sp then return (c.need or 0) > 0 end end
            return false
        end
    else
        Walker.extra_catch = nil
    end
    SoftReset.on_catch_result = function(r)
        if hooks.on_catch_result then pcall(hooks.on_catch_result, r) end
        if type(r) == "table" and r.shiny and r.outcome ~= "fled" and walkOpts.on_shiny then
            pcall(walkOpts.on_shiny, nil, nil, true)
        end
    end

    -- The section's wild ones still wanted, with their levels (data/sweet_spot.lua):
    -- the catcher's risk (team picks - story and hunt), its sweet spot, the
    -- second catcher's choice.
    package.loaded["data.sweet_spot"] = nil
    local SweetSpot = require("data.sweet_spot")
    SweetSpot.setup(battleData, Fighter)
    local function section_targets()
        local need = {}
        for _, e in ipairs(Goals.plan(section, Collection.all(), {}).catch) do
            if e.need > 0 then need[e.species] = true end
        end
        return SweetSpot.targets(section, need)
    end
    if section and Collection.readSram then
        -- (the living dex's copy that stays as it is: never a future catcher
        -- that needs evolving)
        Team.is_keeper = function(m)
            return m.fp ~= nil and Goals.stays(Fighter.no_evolve, m.fp, m.species, Fighter.copies and Fighter.copies(m.fp, m.species) or 1)
        end
        -- (a trapper - team.lua - while the section still needs a target
        -- that can run away: fighter.lua's FLEE, the game's own lists)
        local trapMemo = {}
        Team.trap_needed = function()
            local k = os.time() // 60       -- (one pick asks for every candidate)
            if trapMemo.k == k then return trapMemo.v end
            local v = false
            local okP, p = pcall(Goals.plan, section, Collection.all(), {allShiny = Collection.ALL_SHINY})
            if okP and p then
                for _, c in ipairs(p.catch) do if (c.need or 0) > 0 and Fighter.FLEE[c.species] then v = true end end
            end
            trapMemo = {k = k, v = v}
            return v
        end
        local hbMemo = {}
        Team.headbutt_needed = function()
            if not Tms.need_headbutt() then return false end
            local k = os.time() // 60
            if hbMemo.k == k then return hbMemo.v end
            local v = false
            local okP, p = pcall(Goals.plan, section, Collection.all(), {allShiny = Collection.ALL_SHINY})
            if okP and p then
                local spots = Goals.spots(section, true)
                for _, c in ipairs(p.catch) do
                    if (c.need or 0) > 0 then
                        for _, s in ipairs(spots[c.species] or {}) do if s.method == "headbutt" then v = true end end
                    end
                end
            end
            hbMemo = {k = k, v = v}
            return v
        end
        -- (TM02 in the bag - wTMsHMs D859, one count a TM: the headbutter is
        -- taught it instead of trained 26 levels)
        Team.headbutt_tm = function() return State.read8(0xD859 + Tms.HEADBUTT_TM - 1) > 0 end
        -- (its level: fast enough for every flee-prone target still needed -
        -- their highest level here, the best Speed DV)
        Team.trap_speed_level = function(m)
            if not m.dvs then return 0 end
            local okP, p = pcall(Goals.plan, section, Collection.all(), {allShiny = Collection.ALL_SHINY})
            if not (okP and p) then return 0 end
            local need = {}
            for _, c in ipairs(p.catch) do if (c.need or 0) > 0 and Fighter.FLEE[c.species] then need[c.species] = true end end
            local okL, L = pcall(SweetSpot.outspeed_level, m, SweetSpot.targets(section, need))
            return okL and L or 0
        end
        local riskMemo = {}
        Team.catcher_risk = function(mon, acc)
            local k = os.time() // 60       -- (one pick asks for every candidate)
            if riskMemo.k ~= k then riskMemo = {k = k, targets = section_targets()} end
            return (SweetSpot.catcher_risk(mon, riskMemo.targets, acc))
        end
    end

    local saidBand = nil
    -- The second catcher (team.lua's weak role): the one that weakens most
    -- of the weak ones the main catcher can't.
    local memo = {}     -- (one pick asks for every candidate: the targets and the catcher's part once)
    Team.weak_score = function(m, catcher)
        if not section then return nil end
        local k = (catcher.fp or "?") .. ":" .. (catcher.level or 0) .. ":" .. os.time()
        if memo.k ~= k then
            local t = section_targets()
            memo = {k = k, targets = t, main = SweetSpot.main_cover(catcher, t)}
        end
        return SweetSpot.second_score(m, memo.main, memo.targets)
    end
    local bandKey, lastBand
    local function catcher_plan(party)
        local c = Teamer.current and Teamer.current.catcher
        local now = nil
        for _, m in ipairs(party) do if c and m.fp == c.fp then now = m end end
        local weak, weakNow = Teamer.current and Teamer.current.weak, nil
        Fighter.no_partner = Fighter.no_partner or {}     -- (mark_partners set it)
        if weak and weak.fp then
            Fighter.no_partner[weak.fp] = true
            for _, m in ipairs(party) do if m.fp == weak.fp then weakNow = m end end
        end
        local function weak_training()
            local wl = Teamer.current and Teamer.current.weakLevel
            if weakNow and wl and weakNow.level < wl then
                return {fp = weakNow.fp, species = weakNow.species, level = weakNow.level, target = wl,
                    why = "the second catcher - it weakens the weak ones fastest there, still safely"}
            end
            return nil
        end
        -- (the trapper: to Mean Look's level, then no more EXP - it stays
        -- under Night Shade; never a switch-training partner)
        local trap, trapNow = Teamer.current and Teamer.current.trap, nil
        if trap and trap.fp then
            Fighter.no_partner[trap.fp] = true
            for _, m in ipairs(party) do if m.fp == trap.fp then trapNow = m end end
        end
        local function trap_training()
            local tl = Teamer.current and Teamer.current.trapLevel
            if trapNow and tl and trapNow.level < tl then
                return {fp = trapNow.fp, species = trapNow.species, level = trapNow.level, target = tl,
                    why = "the trapper - Mean Look there, for the targets that run away"}
            end
            return nil
        end
        local hbm, hbNow = Teamer.current and Teamer.current.headbutt, nil
        if hbm and hbm.fp then
            Fighter.no_partner[hbm.fp] = true
            for _, m in ipairs(party) do if m.fp == hbm.fp then hbNow = m end end
        end
        local function headbutt_training()
            local hl = Teamer.current and Teamer.current.headbuttLevel
            if hbNow and hl and hbNow.level < hl then
                return {fp = hbNow.fp, species = hbNow.species, level = hbNow.level, target = hl,
                    why = "the headbutter - Headbutt there, for the trees"}
            end
            return nil
        end
        if not now then return weak_training() or trap_training() or headbutt_training() end
        -- Keep target discovery live (including newly caught species).
        -- Only reuse the damage simulation for identical inputs.
        local targets = section_targets()
        local parts = {now.species, now.level, now.dvs[1], now.dvs[2], table.concat(now.moves, ",")}
        for _, t in ipairs(targets) do
            parts[#parts + 1] = table.concat({t.species, t.low, t.high}, ",")
        end
        local key = table.concat(parts, "|")
        if key ~= bandKey then
            lastBand = SweetSpot.band(now, targets)
            bandKey = key
        end
        local band = lastBand
        local note = string.format("Catcher %s (Lv %d): outspeeds everything still wanted here from Lv %s - its sweet spot; it weakens %d%% of their levels safely there.",
            Names[now.species] or "?", now.level, tostring(band.low or "-"), math.floor(band.cover * 100 + 0.5))
        if note ~= saidBand then say(note); saidBand = note end
        if now.level < band.train then return {fp = now.fp, species = now.species, level = now.level, target = band.train} end
        return weak_training() or trap_training() or headbutt_training()
    end
    local prospectDone = {}
    local prospectFetch = {}
    local hbFetch = {}
    local trapFetch = {}
    -- (who never comes in as a switch-training partner: the second
    -- catcher always - EXP would take it past its level, and a Lv 3-9
    -- Zubat faints; the catcher once at its sweet spot. Set before any
    -- training - the future catcher's too. The starter comes in first.)
    local function mark_partners(party)
        local cur = Teamer.current
        local np = {}
        if cur and cur.weak and cur.weak.fp then np[cur.weak.fp] = true end
        -- (the trapper neither: EXP would take it to Night Shade)
        if cur and cur.trap and cur.trap.fp then np[cur.trap.fp] = true end
        -- (nor the headbutter: EXP would take it past 34, to Slowbro)
        if cur and cur.headbutt and cur.headbutt.fp then np[cur.headbutt.fp] = true end
        -- (a Zubat-line one even before a Center visit names it the second catcher)
        for _, m in ipairs(party) do if m.fp and Team.weak_style(m.species) then np[m.fp] = true end end
        Fighter.no_partner = np
        local nf = {}
        for fp in pairs(np) do nf[fp] = true end
        -- (a fresh catch riding along - Walker.passengers - isn't sent in
        -- either, unless nobody else is left standing)
        local okR, riding = pcall(Walker.passengers)
        if okR and riding then for k in pairs(riding) do if party[k] and party[k].fp then nf[party[k].fp] = true end end end
        Fighter.no_fight = nf
        -- (each one's job, for the moves it keeps - data/moveset.lua's
        -- locks: the catcher's sleep move, the trapper's Mean Look and
        -- sleep move, the second catcher's weakening hit; a Caterpie-line
        -- or Zubat-line one before a Center visit names it)
        local roles = {}
        if cur and cur.catcher and cur.catcher.fp then roles[cur.catcher.fp] = "catcher" end
        if cur and cur.trap and cur.trap.fp then roles[cur.trap.fp] = "trap" end
        if cur and cur.headbutt and cur.headbutt.fp then roles[cur.headbutt.fp] = "headbutt" end
        if cur and cur.weak and cur.weak.fp then roles[cur.weak.fp] = "weak" end
        for _, m in ipairs(party) do
            if m.fp and not roles[m.fp] then
                if Team.style_line(m.species) then roles[m.fp] = "catcher"
                elseif Team.weak_style(m.species) then roles[m.fp] = "weak" end
            end
        end
        Fighter.roles = roles
        -- (who does the catch's jobs in battle: the team's catcher and second
        -- catcher only - not any Caterpie- or Zubat-line one riding along)
        Fighter.jobs = {catcher = cur and cur.catcher and cur.catcher.fp or nil, weak = cur and cur.weak and cur.weak.fp or nil}
        local first = cur and cur.starter and cur.starter.fp or nil
        if not first then
            local line = {}
            for _, id in ipairs(starterLine) do line[id] = true end
            for _, m in ipairs(party) do if line[m.species] and not first then first = m.fp end end
        end
        Fighter.partner_first = first
    end
    -- The catchers' training. The future catcher first, to its sleep move - then a Center visit makes it the catcher (the
    -- second value: why); then catcher_plan (the catcher's sweet spot, the
    -- second catcher's level). Returns the trainee or nil, and a Center reason.
    local function role_next(party, story)
        local pr = Teamer.current and Teamer.current.prospect
        local centerWhy = nil
        if pr then
            local inParty = false
            for _, m in ipairs(party) do if m.fp == pr.mon.fp then inParty = true end end
            if not story and not inParty and pr.mon.fp and not prospectFetch[pr.mon.fp] then
                prospectFetch[pr.mon.fp] = true
                centerWhy = string.format("%s, the future catcher, is in the PC - getting it at a Pokemon Center", Names[pr.mon.species] or "?")
            end
            for _, m in ipairs(party) do
                if m.fp == pr.mon.fp then
                    if m.level < pr.level then
                        return {fp = m.fp, species = m.species, level = m.level, target = pr.level,
                            why = "the future catcher - " .. (battleData.moves[pr.move] and battleData.moves[pr.move][1]:gsub("_", " "):lower() or "its sleep move") .. " there"}
                    elseif story or not prospectDone[m.fp] then
                        -- (the story asks till the Center visit - its done-check asks too)
                        if not story then prospectDone[m.fp] = true end
                        centerWhy = string.format("%s is Lv %d - it takes over as the catcher at a Pokemon Center", Names[m.species] or "?", m.level)
                    end
                end
            end
        end
        -- (the trapper in the PC: a Center visit gets it - once per Pokemon,
        -- the hunt's ask only, as for the future catcher)
        local tp = Teamer.current and Teamer.current.trap
        if not story and not centerWhy and tp and tp.fp and not trapFetch[tp.fp] then
            local inParty = false
            for _, m in ipairs(party) do if m.fp == tp.fp then inParty = true end end
            if not inParty then
                trapFetch[tp.fp] = true
                centerWhy = string.format("%s, the trapper, is in the PC - getting it at a Pokemon Center", Names[tp.species] or "?")
            end
        end
        -- (the headbutter in the PC while it's wanted - a tree spot, or to
        -- train to 34: a Center visit gets it; once per tree spell)
        local hp = Teamer.current and Teamer.current.headbutt
        if not story and not centerWhy and hp and hp.fp and not hbFetch[hp.fp] and Team.headbutt_now and Team.headbutt_now(Teamer.current) then
            local inParty = false
            for _, m in ipairs(party) do if m.fp == hp.fp then inParty = true end end
            if not inParty then
                hbFetch[hp.fp] = true
                centerWhy = string.format("%s, the headbutter, is in the PC - getting it at a Pokemon Center", Names[hp.species] or "?")
            end
        end
        return catcher_plan(party), centerWhy
    end
    -- Who counts when one has fainted: the starter, the
    -- specialists, the catcher once it's done levelling - while it (or the
    -- future one) still trains, only the starter and the specialists.
    if Collection.readSram then
        -- (the switch-training partner's slot: Fighter.partner_first - the starter)
        Walker.partner_slot = function()
            local fp = Fighter.partner_first
            if not fp then return nil end
            for _, m in ipairs(Collection.party()) do if m.fp == fp then return m.slot end end
            return nil
        end
        Walker.core_slots = function()
            local party = Collection.party()
            local cur = Teamer.current
            local want = {}
            if cur then
                if cur.starter and cur.starter.fp then want[cur.starter.fp] = true end
                for _, m in ipairs(cur.specialists or {}) do if m.fp then want[m.fp] = true end end
                if cur.catcher and cur.catcher.fp and section then
                    local okT, t = pcall(role_next, party, true)
                    if okT and not (t and t.fp == cur.catcher.fp) then want[cur.catcher.fp] = true end
                end
            end
            if not (cur and cur.starter) then
                local line = {}
                for _, id in ipairs(starterLine) do line[id] = true end
                for _, m in ipairs(party) do if line[m.species] then want[m.fp or ""] = true end end
            end
            local slots = {}
            -- (by the game's slot: an egg isn't in Collection.party's list)
            for _, m in ipairs(party) do if m.fp and want[m.fp] then slots[m.slot] = true end end
            return slots
        end
    end
    if section and Collection.readSram then
        local repicked = false
        Story.role_next = function()
            -- (the team as it is now - the start's pick came before the second
            -- catcher could be scored)
            if not repicked then
                repicked = true
                Teamer.current = Team.pick(Collection.for_team(starterLine), Teamer.current)
                say("Team as of now: " .. table.concat(Teamer.current.why, " | ") .. ".")
            end
            local party = Collection.party()
            mark_partners(party)
            local t, centerWhy = role_next(party, true)
            if centerWhy then return {center = centerWhy} end
            return t
        end
    end
    -- The Bug-Catching Contest: a side trip on contest days until a
    -- shiny Scyther and a shiny Pinsir are caught - never a gym's blocker.
    -- Set up here, before the story: a contest left running by a restart is
    -- finished first (below); the hunt and Evolve get its side_trip.
    local Contest = require("data.contest")
    Contest.setup(State, World, Walker, Fighter, ButtonWait, Mem, say)
    Contest.soft = SoftReset
    Contest.needed = function(sp)
        local okN, need = pcall(Goals.shiny_needed, M._sections or {section}, Collection.all(), sp, {allShiny = Collection.ALL_SHINY})
        return not okN or need
    end
    Contest.owned = function() return Collection.all() end
    Contest.all_shiny = Collection.ALL_SHINY
    -- (the team's own catcher - Fighter.jobs is only filled before a battle;
    -- right after a restart it's nil and a contest day was lost: "no catcher
    -- to go in with (no lead set)" twice - the stock-take run, 2026-12-05)
    Contest.lead = function()
        local j = Fighter.jobs and Fighter.jobs.catcher
        if j then return j end
        local c = Teamer.current and Teamer.current.catcher
        return c and c.fp or nil
    end
    Contest.order_party = function(fp) return PC.order_party({fp}, {say = say}) end
    Contest.heal = function()
        local w = State.where()
        -- (review, 2026-11-15: the flags, as hunt.lua's Center walk - else
        -- World.route takes every event flag as unset)
        local c = Walker.nearest_center({map = w.map, x = w.x, y = w.y, face = State.facing()},
            State.flag_checker(World.data.flags))
        if c then return Walker.heal_at(c, {}, walkOpts, say) end
    end
    Contest.on_encounter = hooks.on_encounter
    Contest.on_catch_result = Walker.on_catch_result
    Contest.should_stop = hooks.should_stop
    Contest.on_shiny = walkOpts.on_shiny
    Contest.trip_opts = {say = say, walk = walkOpts, should_stop = hooks.should_stop}
    -- (a contest left running by a restart - the park, one Pokemon in the
    -- party: finished first, before the story walks anywhere - the gate's
    -- "finish now?" would send the walker back in; review, 2026-11-15)
    local contestStop = nil
    if Contest.running() then
        local okC, errC = pcall(Contest.side_trip)
        if not okC then say("(The contest went wrong: " .. tostring(errC) .. ")")
        elseif errC == "stopped" then contestStop = "stopped" end
    end
    local ok, why = true, nil
    if contestStop then
        ok, why = false, contestStop
    elseif section then
        ok, why = Story.run(section_steps(false), walkOpts)
    else
        say("Every section's gym in data/sections.lua is beaten - nothing more is built yet.")
    end
    -- The story's done up to here: hunt the section's shinies (data/hunt.lua).
    local hunted = false
    local beaten = {}          -- (the leaders beaten in this run, for the summary)
    if ok and section and Collection.readSram then
        package.loaded["data.hunt"] = nil
        package.loaded["data.evolve"] = nil
        local Hunt = require("data.hunt")
        local Evolve = require("data.evolve")
        Hunt.setup(World, State, Walker, Goals, Collection, say)
        -- (the spot it hunts on, kept across a restart - where the launcher
        -- says: a runtime file, never committed. The tests give none: every
        -- run of theirs rolls for itself.)
        Hunt.ROLL_FILE = hooks.hunt_spot_file
        Hunt.rotation_items = Items
        Hunt.warm_field = field_access
        -- Boxed candidates already have scores from the last pick. A party
        -- member may have levelled or learned a move since then. Reuse the
        -- last target snapshot only as a prediction, checked by second_score.
        Hunt.warm_second = function(slot)
            if not memo.main then return end
            local m = Collection.party()[slot]
            if m and not m.egg and Team.weak_ok(m) then
                SweetSpot.second_score(m, memo.main, memo.targets)
            end
        end
        package.loaded["data.joey"] = nil
        local Joey = require("data.joey")
        Joey.setup(State, World, Walker, Story, Mart, say)
        Joey.on_win = hooks.on_joey
        Hunt.joey = Joey
        Evolve.joey = Joey       -- (his rematches while evolving and levelling too)
        -- The phone: only the best
        -- rematch trainer's number, plus a swarm caller while its swarm's
        -- Pokemon is still needed - Ralph for the Qwilfish. From section 2
        -- the money comes from Big Mushrooms (item_farm), so Joey ($95 an
        -- hour, a long walk each time) is deleted; Ralph stays after
        -- Goldenrod as the best payer ($444 an hour).
        package.loaded["data.callers"] = nil
        local Callers = require("data.callers")
        Callers.setup(State, World, Story, Mem, say)
        Callers.context = function(owned)
            local idx = 0
            for i, sec in ipairs(sections) do if sec == section then idx = i end end
            return {
                section = idx,
                mushrooms = idx >= 2,
                -- (a shiny of it not owned yet - Qwilfish: Ralph is wanted
                -- till one is caught)
                -- (the swarm makes it much commoner - Goals.SWARM_PRIORITY:
                -- Qwilfish only there, Yanma 30x, Dunsparce 40x - and the
                -- swarm's map is one this section hunts on; review,
                -- 2026-11-15: Anthony's Dark Cave swarm was waited for in
                -- section 2, which never goes there)
                swarm_needed = function(sp)
                    local helps = false
                    for _, t in pairs(Callers.TRAINERS) do
                        if t.swarm and t.swarm.species == sp then
                            local here = false
                            -- (a fish swarm only on the section's fishing maps, a walking one on its maps)
                            local where = t.swarm.how == "fish" and (section.fishMaps or {}) or (section.maps or {})
                            for _, mp in ipairs(where) do
                                if mp == t.swarm.map then here = true end
                            end
                            -- (the best rod owned, else the section's - review, 2026-11-15)
                            local rodNow = (Goals.rod and Goals.rod()) or section.rod or "old"
                            if here and Goals.swarm_factor(sp, t.swarm.map, {method = t.swarm.how, rod = rodNow}) >= Goals.SWARM_PRIORITY then helps = true end
                        end
                    end
                    if not helps then return false end
                    for _, m in ipairs(owned or Collection.all()) do if m.species == sp and m.shiny then return false end end
                    return true
                end,
            }
        end
        Callers.farming = function() return Joey.state ~= nil and Joey.state.farming == true end
        Callers.on_win = function(id, gained)
            local t = Callers.TRAINERS and Callers.TRAINERS[id]
            local key = t and t.name and t.name:match("(%S+)$")
            if key and hooks.on_money then pcall(hooks.on_money, key:lower(), gained)
            elseif hooks.on_joey then pcall(hooks.on_joey, gained) end
        end
        -- (worked out now, not from the last round's plan - right after
        -- Falkner it would still be section 1's; review, 2026-11-14)
        Joey.enabled = function()
            -- Swarm targets never affect the best paying trainer.
            local ctx = Callers.context()
            ctx.swarm_needed = nil
            local okW, w = pcall(Callers.wanted, ctx)
            if okW and type(w) == "table" then return w[15] ~= nil end
            return Callers.wants(15)
        end
        Hunt.callers = Callers
        -- (a walking spot's round: the pacing on the Bicycle when it's owned -
        -- data/bike.lua, opts.bike = true on the pacing walks' own copy of o,
        -- so heal trips, Joey and the phone keep theirs - and the spot's map
        -- for the radio. No radio here: the walk there may leave from
        -- another map - review, 2026-11-15)
        Hunt.before_walk_hunt = function(spot, o)
            radioSpotMap = spot and spot.map or nil
            local B = Walker.bike
            if o and B and B.owned then
                local okB, owned = pcall(B.owned)
                if okB and owned then o.bike = true end
            end
            return nil
        end
        -- (after each pace walk that ends on the spot's own map: the March -
        -- nothing pressed once it's on; a map change or a mount ended it)
        Hunt.on_pace = function(spot, o)
            if not spot then return end -- interrupted in transit, keep the radio off
            if spot.map then radioSpotMap = spot.map end
            radio_march(o)
            return nil
        end
        -- (the Bug-Catching Contest: first thing in every hunt round and
        -- every evolve round, and from the hunt's spare-time training -
        -- data/hunt.lua and data/evolve.lua; contract stopT, did -
        -- Contest.side_trip returns nil, true after a trip. Set up before
        -- the story, for a contest left running by a restart.)
        Hunt.side_trip = Contest.side_trip
        Hunt.side_due = Contest.due
        Evolve.side_trip = Contest.side_trip
        -- (while a swarm the hunt still needs is awaited - Ralph registered,
        -- his swarm off today: his home map and maps without phone service
        -- count less, in the roll and for training - he can't call there)
        Hunt.swarm_wait = function()
            local ctx = Callers.context()
            -- (a weekly call due - Ralph on a Wednesday morning: same - it
            -- can't be made from his own route or a map without signal)
            local okD, dueId, dueHome = pcall(Callers.weekly_due, ctx)
            if okD and dueId and dueHome then return dueHome end
            local okW, w = pcall(Callers.wanted, ctx)
            if not (okW and type(w) == "table") then return nil end
            for id in pairs(w) do
                local t = Callers.TRAINERS[id]
                if t and t.swarm and ctx.swarm_needed(t.swarm.species) and Callers.registered(id) and not Callers.swarm_on(id) then return t.home end
            end
            return nil
        end
        Evolve.RUNNER_EDGE = 0.15
        local wantMemo, wantMemoAt = {}, -1
        local function wanted(sp)
            local now = os.time() // 60
            if now ~= wantMemoAt then wantMemo, wantMemoAt = {}, now end
            if wantMemo[sp] == nil then wantMemo[sp] = (Walker.shiny_wanted and Walker.shiny_wanted(sp)) and true or false end
            return wantMemo[sp]
        end
        Evolve.map_weight = function(mp, time)
            local w = Hunt.phone_factor(mp)
            local rows = time and battleData.wild_grass and battleData.wild_grass[mp]
            local list = rows and rows[time]
            if not list then return w end
            local runners, others, seen = 0, 0, {}
            for _, r in ipairs(list) do
                local sp = r[2]
                if not seen[sp] then
                    seen[sp] = true
                    if wanted(sp) then
                        if Fighter.FLEE[sp] or (Fighter.species_trappable and Fighter.species_trappable(sp, r[1])) then runners = runners + 1
                        else others = others + 1 end
                    end
                end
            end
            if runners > 0 then w = w / (1 + Evolve.RUNNER_EDGE * runners / (runners + others)) end
            return w
        end
        -- Training while hunting: the team's fighters (starter + specialists)
        -- under the next big fight's top level +2, one at a time.
        -- The catcher first, but only to its sweet spot (data/sweet_spot.lua:
        -- the level it outspeeds every species still wanted here) - past it,
        -- fewer of them can be weakened safely; once there it's kept out of
        -- switch-training (Fighter.no_partner).
        -- A regular one for an empty catcher or second-catcher slot: only when nothing owned can do the job. The catcher
        -- first: a Caterpie, Metapod or Butterfree; then the second catcher, if the catcher leaves weak
        -- target levels it can't weaken safely.
        local function wild_mon(sp, L) return {key = "wild", species = sp, level = L, dvs = {0x88, 0x88}, moves = SweetSpot.wild_moves(sp, L)} end
        Hunt.role_catch = function(time, spot)
            local pick = Team.pick(Collection.for_team(starterLine), Teamer.current)
            local test, job
            if not pick.catcher and not pick.prospect then
                job = "catcher"
                test = function(m)
                    if not Team.catcher_tier(m) then return false end
                    return Team.catcher_score(m) ~= nil or Team.prospect(m, 100) ~= nil
                end
            elseif (pick.catcher or pick.prospect) and not pick.weak and Team.weak_score then
                -- (the Zubat right away - also while the future catcher still
                -- trains: then measured against what it will be)
                local c = pick.catcher or pick.prospect.as
                -- (needed at all? the catcher covers every weak level: no)
                local t = section_targets()
                local main = SweetSpot.main_cover(c, t)
                local left = false
                for _, x in ipairs(t) do for l = x.low, x.high do if not main[x.species .. ":" .. l] then left = true end end end
                if left then
                    job = "second catcher"
                    test = function(m) return Team.weak_ok(m) and Team.weak_score(m, c) ~= nil end
                end
            end
            if not test and not pick.trap and Team.trap_needed and Team.trap_needed() then
                job = "trapper"
                test = function(m) return Team.trap_style(m.species) and Team.trap_level(m) ~= nil end
            end
            if not test then return nil end
            local want = {}
            for sp in pairs(Goals.spots(section)) do
                want[sp] = function(L) return test(wild_mon(sp, L)) end
            end
            local WHO = {catcher = "Caterpie", ["second catcher"] = "Zubat", trapper = "Gastly"}
            return want, string.format("No %s yet - the next regular %s gets caught for the job.", job, WHO[job] or "one")
        end
        -- Where to go for a missing catcher:
        -- no catcher nor future one - a Caterpie line one; the Butterfree
        -- trained (an actual catcher) but no second catcher - a Zubat.
        Hunt.role_species = function()
            local pick = Team.pick(Collection.for_team(starterLine), Teamer.current)
            local want, job = {}, nil
            if not pick.catcher and not pick.prospect then
                job = "catcher"
                for id = 1, 251 do if Team.style_line(id) then want[#want + 1] = id end end
            elseif pick.catcher and not pick.weak then
                local t = section_targets()
                local main = SweetSpot.main_cover(pick.catcher, t)
                local left = false
                for _, x in ipairs(t) do for l = x.low, x.high do if not main[x.species .. ":" .. l] then left = true end end end
                if left then
                    job = "second catcher"
                    for id = 1, 251 do if Team.weak_style(id) then want[#want + 1] = id end end
                end
            end
            -- (no trapper while a target that runs away is still needed: a
            -- regular Gastly - Route 31 or Sprout Tower at night. Only when
            -- role_catch would catch it too: not while a second catcher is
            -- still owed for the future catcher - role_catch takes that job
            -- first and wouldn't catch a Gastly there; review, 2026-11-14)
            local secondOwed = false
            if #want == 0 and (pick.catcher or pick.prospect) and not pick.weak then
                local c = pick.catcher or pick.prospect.as
                local t = section_targets()
                local main = SweetSpot.main_cover(c, t)
                for _, x in ipairs(t) do for l = x.low, x.high do if not main[x.species .. ":" .. l] then secondOwed = true end end end
            end
            if #want == 0 and not secondOwed and not pick.trap and Team.trap_needed and Team.trap_needed() then
                job = "trapper"
                for id = 1, 251 do if Team.trap_style(id) then want[#want + 1] = id end end
            end
            if #want == 0 then return nil end
            return want, job
        end
        Hunt.training = {
            next = function()
                local party = Collection.party()
                mark_partners(party)
                local c, centerWhy = role_next(party)
                if centerWhy then Hunt.needCenter = centerWhy end
                if c then return c end
                if not Story.next_big_fight() then return nil end
                local target = Story.target_level("next")
                for _, f in ipairs(Teamer.fighters()) do
                    for _, m in ipairs(party) do
                        if m.fp == f.fp and m.level < target then
                            return {fp = f.fp, species = m.species, level = m.level, target = target}
                        end
                    end
                end
                return nil
            end,
            -- (Teamer.front: a Center visit keeps the trainee in front too)
            front = function(fp) Teamer.front = fp; PC.order_party({fp}, {say = say}) end,
            restore = function()
                Teamer.front = nil
                if not Teamer.current then return end
                local _, order = Teamer.plan_moves(Teamer.current, Collection.party(), Collection.current_box(), 0, true)
                if order[1] then PC.order_party({order[1]}, {say = say}) end
            end,
            ensure_order = function()
                if Teamer.front or not Teamer.current then return end
                local party = Collection.party()
                local _, order = Teamer.plan_moves(Teamer.current, party, Collection.current_box(), 0, true)
                if Teamer.lead_out_of_place(order, party) then
                    -- (who leads here: the catcher - or the trapper where a
                    -- target can run away; the message said "the catcher" either way)
                    local leadName = "the catcher"
                    for _, m in ipairs(party) do if m.fp == order[1] then leadName = Names[m.species] or leadName end end
                    say(string.format("Putting the hunting order back - %s in front.", leadName))
                    -- (false: it didn't work - the hunt tries again soon, not
                    -- in 10 minutes)
                    return PC.order_party({order[1]}, {say = say})
                end
            end,
        }
        -- The trapper leads where a target that can run away is hunted: the spot's needed species -> Team.trap_lead.
        -- true when that changed (the hunt puts the order right at once).
        -- Only shinies still needed are caught: wanted while the plan still
        -- needs one - this section or a later one (Growlithe for Arcanine);
        -- one not in the section's plan at all is caught. An extra one is
        -- counted in shiny_skipped.txt - the overlay's "3/2" - and run from.
        local SKIP_FILE = dir .. "data/shiny_skipped.txt"
        local skipped = {}
        do
            local f = io.open(SKIP_FILE, "r")
            if f then
                for line in f:lines() do local sp, n = line:match("^(%d+)=(%d+)$"); if sp then skipped[tonumber(sp)] = tonumber(n) end end
                f:close()
            end
        end
        Hunt.skipped = function() return skipped end
        -- (every section's plan, not just this one's catch list - goals.lua
        -- shiny_needed; an error: caught, never lost)
        Walker.shiny_wanted = function(sp, level, dv1, dv2)
            local owned, opts = Collection.all(), {allShiny = Collection.ALL_SHINY}
            local okN, need = pcall(Goals.shiny_needed, M._sections or {section}, owned, sp, opts)
            if not okN then return true end
            -- The clip needs its phase when the battle ends. Use the same
            -- snapshot as the decision plus this opponent. The walker only
            -- sends it on success. Actual ownership still comes from RAM.
            if need and level and section then
                owned[#owned+1] = {species=sp, level=level, dvs={dv1,dv2},
                    shiny=Collection.shiny(dv1,dv2), key="wild", fp="wild"}
                local okP, plan = pcall(Goals.plan, section, owned, opts)
                if okP and plan then return need, {caught=Hunt.secured(plan), total=plan.total} end
            end
            return need
        end
        Walker.on_shiny_skipped = function(sp)
            skipped[sp] = (skipped[sp] or 0) + 1
            local f = io.open(SKIP_FILE, "w")
            if f then
                local keys = {}
                for k in pairs(skipped) do keys[#keys + 1] = k end
                table.sort(keys)
                for _, k in ipairs(keys) do f:write(k, "=", skipped[k], "\n") end
                f:close()
            end
            local okP, p = pcall(Goals.plan, section, Collection.all(), {allShiny = Collection.ALL_SHINY})
            if okP and p then pcall(Hunt.tell_overlay, p, hooks) end
        end
        -- Game Corner prizes the gym's gate left for later (short of money or
        -- the Coin Case): bought by the errand once SoftReset.blocked says the
        -- money's there - every new hunt spot, at most once in PRIZE_RETRY
        -- seconds (review, 2026-11-15: never a stop for money).
        local prizeLater, prizeTriedAt, PRIZE_RETRY = {}, 0, 1800
        local function prize_errand(eo)
            if next(prizeLater) == nil or os.time() - prizeTriedAt < PRIZE_RETRY then return false end
            prizeTriedAt = os.time()
            for key in pairs(prizeLater) do
                local spec = SoftReset.GIFTS[key]
                local fn = spec and spec.flag and World.data.flags[spec.flag]
                if not spec or (fn and State.flag(fn)) then
                    prizeLater[key] = nil
                elseif not SoftReset.blocked(spec, {}) then
                    say(string.format("The money's there now - off to the Game Corner for the %s prize.", key))
                    local go = Story.gift_opts(key)
                    go.say, go.walk = say, eo
                    local okS, res, whyS = pcall(SoftReset.gift_until_shiny, spec, go)
                    if okS and res then prizeLater[key] = nil
                    elseif not okS then say("(The prize went wrong: " .. tostring(res) .. ")")
                    else say("(The " .. key .. " prize didn't work out: " .. tostring(whyS) .. " - later.)") end
                    return true
                end
            end
            return false
        end
        Hunt.errand = function()
            local eo = {}
            for k, v in pairs(walkOpts) do eo[k] = v end
            local did = Items.errand(eo)
            if prize_errand(eo) then did = true end
            Tms.fighters = Held.fighters
            local okT, whyT = pcall(Tms.teach, {say = say})
            if not okT then say("(TM teaching went wrong: " .. tostring(whyT) .. ")") end
            local okG, whyG = pcall(GameCorner.tm_errand, {say = say, walk = eo})
            if okG and whyG == true then
                local okT2, whyT2 = pcall(Tms.teach, {say = say})
                if not okT2 then say("(TM teaching went wrong: " .. tostring(whyT2) .. ")") end
            end
            if not okG then say("(The Game Corner went wrong: " .. tostring(whyG) .. ")") end
            local okH, why = pcall(Held.equip, {say = say})
            if not okH then say("(Held items went wrong: " .. tostring(why) .. ")") end
            pcall(Walker.boost, say)
            return did
        end
        local function needs_trap(list, spot)
            -- (a runner: the flee list, or Teleport / Roar / Whirlwind at the
            -- level it's met at here - Abra; the replay test, 2026-11-15)
            local rows = spot and spot.map and battleData.wild_grass and battleData.wild_grass[spot.map]
            local function level_of(sp)
                local top = nil
                for _, t in ipairs({"morn", "day", "nite"}) do
                    for _, r in ipairs(rows and rows[t] or {}) do if r[2] == sp and (not top or r[1] > top) then top = r[1] end end
                end
                return top
            end
            local f = false
            for _, sp in ipairs(list or {}) do
                if Fighter.FLEE[sp] or (Fighter.species_trappable and Fighter.species_trappable(sp, level_of(sp))) then f = true end
            end
            return f
        end
        local prepared
        Hunt.warm_lead = function(list, spot)
            prepared = {map = spot.map, species = table.concat(list or {}, ","), trap = needs_trap(list, spot)}
        end
        Hunt.lead_for = function(list, spot)
            local f
            if prepared and spot and prepared.map == spot.map and prepared.species == table.concat(list or {}, ",") then
                f = prepared.trap
            else
                f = needs_trap(list, spot)
            end
            f = f and Teamer.current ~= nil and Teamer.current.trap ~= nil
            -- (only a trapper that knows Mean Look leads - a shiny Gastly
            -- that just took the job from a trained regular one is trained
            -- first; till then the catcher leads, as with no trapper -
            -- review, 2026-11-14)
            f = f and Team.trap_level(Teamer.current.trap) == 0
            if (Team.trap_lead or false) == f then return false end
            Team.trap_lead = f
            if f then
                say(string.format("A target here can run away - %s leads: Mean Look first, so it can't.", Names[Teamer.current.trap.species] or "the trapper"))
                -- (put in the PC while no target ran - a full party: a
                -- Center visit gets it, as for the headbutter; it was
                -- announced as the lead from the box - the stress test,
                -- 2026-12-12)
                local t = Teamer.current.trap
                local inParty = false
                for _, m in ipairs(Collection.party()) do if t.fp and m.fp == t.fp then inParty = true end end
                if t.fp and not inParty then
                    Hunt.needCenter = string.format("%s, the trapper, is in the PC - getting it at a Pokemon Center", Names[t.species] or "?")
                end
            end
            return true
        end
        -- Chat picks who leads. The lead is only who's sent out first: for
        -- a wanted one the catcher still comes in, at the cost of a turn -
        -- so never where a target here can end the battle by itself in that
        -- turn (it runs away, Teleport, Roar, Whirlwind:
        -- Fighter.species_can_escape at the level it's met at), nor while
        -- someone's in training (the trainee leads). Who may be picked: the
        -- team's own in the party, behind the lead - no egg, none fainted.
        -- The pick is kept in front through Teamer.chat_lead (the hunt's
        -- order check puts it there, and back) until the bot needs the
        -- front itself or the pick can't lead any more: then it's taken
        -- back, and said.
        -- Hunt.lead_options(list, spot, training) -> {can, why, options =
        -- {{fp, species, level, name}}, lead (the name in front), changed
        -- (the pick was taken back just now)}.
        Hunt.lead_options = function(list, spot, training)
            local party = Collection.party()
            local rows = spot and spot.map and battleData.wild_grass and battleData.wild_grass[spot.map]
            local function level_of(sp)
                local top = nil
                for _, t in ipairs({"morn", "day", "nite"}) do
                    for _, r in ipairs(rows and rows[t] or {}) do if r[2] == sp and (not top or r[1] > top) then top = r[1] end end
                end
                return top
            end
            local why = nil
            if not Teamer.current then why = "the team isn't picked yet"
            elseif not spot then why = "nothing still needed shows up right now"
            elseif training or Teamer.front then why = "the bot is training its team"
            elseif Team.trap_lead then why = "a target here can run away - the trapper leads"
            else
                for _, sp in ipairs(list or {}) do
                    if Fighter.species_can_escape and Fighter.species_can_escape(sp, level_of(sp)) then
                        why = string.format("%s could get away in the turn a switch takes", Names[sp] or "a target here")
                        break
                    end
                end
            end
            local changed = false
            if Teamer.chat_lead then
                local m = nil
                for _, p in ipairs(party) do if p.fp == Teamer.chat_lead then m = p end end
                local gone = why or (not m and "it left the party") or (m.egg and "it left the party") or ((m.hp or 0) == 0 and "it fainted") or nil
                if gone then
                    say(string.format("Chat's lead%s steps back - %s.", m and (" " .. (Names[m.species] or "")) or "", gone))
                    Teamer.chat_lead = nil
                    changed = true
                end
            end
            local options, leadFp = {}, nil
            if not why then
                -- (the team's own: its jobs' holders - not one just caught
                -- and on its way to the box)
                local team, planned = Teamer.current, {}
                local function mine(m) if m then planned[PC.fingerprint(m)] = true end end
                mine(team.starter); mine(team.catcher); mine(team.hm); mine(team.trap); mine(team.headbutt); mine(team.weak); mine(team.healer)
                for _, m in ipairs(team.specialists or {}) do mine(m) end
                -- (the one that leads anyway isn't an option: chat's pick,
                -- else the catcher - the hunt's own lead, which the order
                -- check may only now be putting in front; the replay test,
                -- 2026-11-24: the poll offered Butterfree, in front already)
                leadFp = Teamer.chat_lead or (team.catcher and PC.fingerprint(team.catcher)) or nil
                for i, p in ipairs(party) do
                    if p.fp ~= leadFp and not (i == 1 and not leadFp) and planned[p.fp] and not p.egg and (p.hp or 0) > 0 then
                        options[#options + 1] = {fp = p.fp, species = p.species, level = p.level, name = Names[p.species] or ("No. " .. tostring(p.species))}
                    end
                end
                if #options == 0 then why = "nobody else in the party can lead" end
            end
            local lead = party[1]
            for _, p in ipairs(party) do if leadFp and p.fp == leadFp then lead = p end end
            return {can = why == nil, why = why, options = options, changed = changed,
                lead = lead and not lead.egg and (Names[lead.species] or nil) or nil}
        end
        -- (the poll's winner: true, or false and why not)
        Hunt.lead_set = function(fp)
            for _, p in ipairs(Collection.party()) do
                if p.fp == fp and not p.egg and (p.hp or 0) > 0 then
                    Teamer.chat_lead = fp
                    say(string.format("Chat picked %s to lead.", Names[p.species] or "it"))
                    return true
                end
            end
            return false, "it isn't in the party any more"
        end
        -- Fishing and Headbutt spots. The headbutter
        -- comes into the party at a tree spot (Team.headbutting), and goes
        -- back to the box after.
        Hunt.field = Field
        Hunt.tid = trainer_id
        Hunt.on_spot = function(spot)
            local hb = spot.method == "headbutt"
            if (Team.headbutting or false) == hb then return false end
            Team.headbutting = hb
            if hb then
                -- (in the PC: a Center visit gets it - role_next's fetch)
                hbFetch = {}
                local h = Teamer.current and Teamer.current.headbutt
                local inParty = false
                for _, m in ipairs(Collection.party()) do if h and m.fp == h.fp then inParty = true end end
                if h and not inParty then
                    Hunt.needCenter = string.format("%s, the headbutter, is in the PC - getting it at a Pokemon Center for the trees", Names[h.species] or "?")
                end
            end
            return true
        end
        Evolve.setup(battleData, World, State, Walker, Goals, Collection, PC, Teamer, Fighter, say)
        Hunt.train_map = function(time, fp) return Evolve.best_training_map(section, time, fp) end
        -- The hunt's spare time - nothing needed shows up at this time of day,
        -- or no way to any spot: the evolutions first, then
        -- whoever is under the training target, else the lowest-level
        -- fighter (else anyone in the party) - on the best EXP grass now.
        Hunt.idle = function(time, still)
            local io = {}
            for k, v in pairs(walkOpts) do io[k] = v end
            io.idle = still
            local ok, why = Evolve.run(section, io)
            if not ok then return why, true end
            local did = not still()     -- (evolving took the time: no wait after)
            local flag = State.flag_checker(World.data.flags)
            local said = nil
            while still() do
                local party = Collection.party()
                local fp, why2 = nil, nil
                local tr = Hunt.training and Hunt.training.next()
                if tr and type(tr.fp) == "string" then fp, why2 = tr.fp, string.format("to Lv %d", tr.target) end
                if not fp then
                    local low = nil
                    -- (Lv 100 gets no EXP: never "levelled" - the stock-take run,
                    -- 2026-12-08, a Lv 100 Feraligatr fought and ran for hours)
                    for _, f in ipairs(Teamer.fighters()) do if f.level < 100 and (not low or f.level < low.level) then low = f end end
                    -- (anyone in the party only when the team has no fighters
                    -- at all: never the HM slave or the second catcher just
                    -- because the fighters are all Lv 100 - the stock-take run,
                    -- 2026-12-08, a Lv 10 Krabby led on Route 28 and fainted)
                    if not low and #Teamer.fighters() == 0 then
                        for _, m in ipairs(party) do
                            if not m.egg and (m.hp or 1) > 0 and m.level < 100 and (not low or m.level < low.level) then low = {fp = PC.fingerprint(m), level = m.level} end
                        end
                    end
                    fp = low and low.fp
                end
                if not fp then return nil, did end
                local mon = nil
                for _, m in ipairs(party) do if PC.fingerprint(m) == fp then mon = m end end
                if not mon then return nil, did end
                Teamer.front = fp
                local first = party[1]
                if not first or PC.fingerprint(first) ~= fp then PC.order_party({fp}, {say = say}) end
                -- (Joey meanwhile too - the one levelling leads his battle)
                if Hunt.joey then
                    local jo = {}
                    for k, v in pairs(walkOpts) do jo[k] = v end
                    jo.trainee, jo.trainTrainer = fp, true
                    local stopJ = Hunt.joey.look_after(jo)
                    if stopJ then Teamer.front = nil; return stopJ, true end
                end
                local okT, whyT = Evolve.pace_train(section, walkOpts, flag, function(name, avg, perMin)
                    local key = fp .. "|" .. name
                    if key ~= said then
                        said = key
                        say(string.format("Levelling %s (Lv %d%s) on %s (wild Lv ~%d%s) meanwhile, switch-training.",
                            Goals.name(mon.species), mon.level, why2 and (", " .. why2) or "", name, math.floor(avg + 0.5),
                            perMin and string.format(", ~%d EXP a minute for it", perMin) or ""))
                    end
                end, function()
                    if not still() then return true end
                    -- (in front again after a Center put the order back, as
                    -- evolve's training does - the walker runs from every wild
                    -- one while someone else leads; gone from the party: over)
                    local p = Collection.party()
                    local here = false
                    for _, m in ipairs(p) do if PC.fingerprint(m) == fp then here = true end end
                    if not here then return true end
                    if PC.fingerprint(p[1]) ~= fp then PC.order_party({fp}, {say = say}) end
                    return false
                end)
                Teamer.front = nil
                did = true
                if not okT then return whyT, did end
            end
            return nil, did
        end
        walkOpts.allShiny = Collection.ALL_SHINY
        -- Section by section: the story's steps, the hunt and evolving, then the
        -- gym leader - and on into the next section.
        while true do
        say(string.format("The story's done up to %s - now every shiny of %s.", section.leader or "the gym", section.name))
        -- Hunt, then evolve - and back to hunting if a copy has to be caught again.
        local recovered = {}
        local function recover(what, err)
            if err == "stopped" or err == "shiny" or err == "box full" then return false end
            -- (the never-stuck guard's STALL - data/guard.lua: it's raised
            -- again at every frame till the supervisor resets it, so a retry
            -- here only burns the hour's tries in one frame - up to
            -- data/supervisor.lua, whose recovery comes next)
            if tostring(err):find("STALL:", 1, true) then
                say(string.format("%s stood still too long - handing it to the recovery.", what))
                return false
            end
            if walkOpts.should_stop and walkOpts.should_stop() then return false end
            local now, keep = os.time(), {}
            for _, t in ipairs(recovered) do if now - t < 3600 then keep[#keep + 1] = t end end
            recovered = keep
            if #recovered >= M.RECOVER_PER_HOUR then
                say(string.format("%s went wrong %d times in an hour - stopping, so it doesn't loop.", what, #recovered + 1))
                return false
            end
            recovered[#recovered + 1] = now
            say(string.format("%s went wrong (%s) - recovering and going on (%d of %d this hour).",
                what, tostring(err), #recovered, M.RECOVER_PER_HOUR))
            Hunt.needCenter = "Recovering"
            return true
        end
        -- The gym's last gate (Goals.gym_ready - review, 2026-11-15): the
        -- blocking Game Corner prizes and the story's gifts, which neither the
        -- hunt (plan.catch) nor Evolve (plan.evolve) see to. nil: ready;
        -- true: something done - hunt and evolve again (a bought Cubone
        -- to Marowak, a hatched Togepi to Togetic); false, why: not now.
        local GATE_TRIES, HATCH_ROUNDS = 2, 200      -- (200 x 40 paces: past the Odd Egg's 5,120 steps)
        local gateTries = {}
        local function gym_gate()
            local okP, plan = pcall(Goals.plan, section, Collection.all(), {allShiny = Collection.ALL_SHINY})
            if not (okP and plan) then return false, "the plan failed: " .. tostring(plan) end
            local ready, whyG, whatG, e = Goals.gym_ready(plan)
            if ready then return nil end
            -- (a prize already left for later: not again at this gate)
            if whatG == "prize" and e and prizeLater[e.key] then return nil end
            local k = tostring(whatG) .. ":" .. tostring(e and (e.key or e.species))
            gateTries[k] = (gateTries[k] or 0) + 1
            if gateTries[k] > GATE_TRIES then return false, string.format("%s (tried %d times)", whyG, gateTries[k] - 1) end
            say(string.format("Not %s yet: %s.", section.leader or "the gym", whyG))
            if whatG == "prize" or whatG == "gift" then
                local spec = e and (SoftReset.GIFTS[e.key] or (SoftReset.STATICS and SoftReset.STATICS[e.key]))
                if not spec then return false, whyG .. " - no soft-reset entry for " .. tostring(e and e.key) end
                -- (a prize short of money or the Coin Case: never a stop - the
                -- leader now, the prize bought later by the errand once the
                -- money's there; review, 2026-11-15: a 24/7 run must not end on it)
                if whatG == "prize" then
                    local blk = SoftReset.blocked(spec, {})
                    if blk and (tostring(blk):match("money") or tostring(blk):match("Coin Case")) then
                        prizeLater[e.key] = true
                        say(string.format("The %s prize waits: %s - bought later, once the money is there.", tostring(e.key), blk))
                        return nil
                    end
                end
                -- (the walker's own options: a shiny met on the way is caught
                -- as on any walk - review, 2026-11-15)
                local go = Story.gift_opts(e.key)
                go.say, go.walk = say, walkOpts
                local okS, res, whyS = pcall(spec.kind == "static" and SoftReset.static_until_shiny or SoftReset.gift_until_shiny, spec, go)
                if not okS then return false, "the soft reset went wrong: " .. tostring(res) end
                if not res then
                    if whyS == "stopped" then return false, "stopped" end
                    if whyS == "shiny" or tostring(whyS):match("^SHINY") or tostring(whyS):match("shiny$") then return false, "shiny" end
                    return false, whyG .. " - " .. tostring(whyS)
                end
                return true
            elseif whatG == "egg" then
                local flag = State.flag_checker(World.data.flags)
                for _ = 1, HATCH_ROUNDS do
                    if walkOpts.should_stop and walkOpts.should_stop() then return false, "stopped" end
                    local okT, whyT = Evolve.pace_train(section, walkOpts, flag)
                    if not okT then return false, "walking to hatch it: " .. tostring(whyT) end
                    local okQ, q = pcall(Goals.plan, section, Collection.all(), {allShiny = Collection.ALL_SHINY})
                    local _, _, w2 = Goals.gym_ready(okQ and q or nil)
                    if w2 ~= "egg" then return true end
                end
                return false, whyG .. " - still not hatched"
            end
            return false, whyG
        end
        local rounds = 0
        -- (inside the Elite Four's rooms - walled in once entered: no hunt,
        -- no evolving trip, no gate - straight on with the League step. A
        -- start in Will's room looped on "no way to the grass on
        -- VictoryRoad", the replay test, 2026-12-06)
        local LEAGUE = {WillsRoom = true, KogasRoom = true, BrunosRoom = true, KarensRoom = true, LancesRoom = true, HallOfFame = true}
        local wL = State.where()
        local inLeague = wL and wL.map and World.data.maps[wL.map] and LEAGUE[World.data.maps[wL.map].name]
        if inLeague then
            say("Inside the Elite Four's rooms - on with the League; hunting and evolving wait.")
            ok, why = true, nil
            rounds = 50
        end
        while rounds < 50 do
            local okR, a, b = pcall(Hunt.run, section, walkOpts)
            if okR then ok, why = a, b else ok, why = false, "error: " .. tostring(a) end
            if not ok then
                if not recover("The hunt", why) then break end
            else
                okR, a, b = pcall(Evolve.run, section, walkOpts)
                if okR then ok, why = a, b else ok, why = false, "error: " .. tostring(a) end
                if ok then
                    local gate, gateWhy = gym_gate()
                    if gate == nil then break end                  -- (ready: on to the leader)
                    ok, why = false, gateWhy or "the gym's gate"   -- (not ready: never the leader on this)
                    if gate == false then
                        -- (the Stop button during a soft reset or the hatching walk: said as Stop;
                        -- a shiny met on the way: "shiny", so the run pauses for it)
                        if walkOpts.should_stop and walkOpts.should_stop() then why = "stopped"
                        elseif gateWhy ~= "shiny" then say(string.format("%s can't be fought yet: %s - stopping here.", section.leader or "The gym", tostring(gateWhy))) end
                        break
                    end
                    rounds = rounds + 1                            -- (done something: hunt and evolve again)
                elseif why == "catch" then rounds = rounds + 1
                elseif not recover("Evolving", why) then break end
            end
        end
        hunted = ok
        if not ok then break end
        -- The gym leader: only now - every shiny the section holds caught
        -- and evolved.
        local leaderSteps = section_steps(true)
        if #leaderSteps == 0 then
            say(string.format("%s: no gym-leader step for %s in data/story_steps.lua - stopping here.", section.name, section.leader or "the gym"))
            break
        end
        say(string.format("%s: every shiny that holds up %s is caught and evolved - now %s.", section.name, section.leader or "the gym", section.leader or "the gym"))
        if hooks.on_stage then pcall(hooks.on_stage, "EVERY SHINY CAUGHT - ON TO " .. string.upper(section.leader or "the gym")) end
        ok, why = Story.run(leaderSteps, walkOpts)
        if not ok then hunted = false; break end
        local done = section
        beaten[#beaten + 1] = done.leader or done.name
        section = Goals.current(sections, function(f) local n = World.data.flags[f]; return n ~= nil and State.flag(n) end)
        if not section or section == done then
            if section == done then ok, why, hunted = false, "the gym flag isn't set after " .. tostring(done.leader), false end
            section = done
            break
        end
        -- The next section: its plan and overlay, then its story.
        say(string.format("%s is beaten - on to %s.", done.leader or "The gym", section.name))
        section_setup()
        if hooks.on_stage then pcall(hooks.on_stage, nil) end      -- (the new section's story: "ANY SHINY" again)
        ok, why = Story.run(section_steps(false), walkOpts)
        if not ok then hunted = false; break end
        end
    end
    local minutes = (emu.framecount() - f0) / 59.73 / 60
    local summary
    if ok and hunted then
        summary = string.format("%s beaten - every section built so far is done (the next one isn't built yet). %.1f minutes at 1x.",
            table.concat(beaten, ", "), minutes)
        if #beaten == 0 then
            summary = string.format("%s: every shiny that holds up %s is caught and evolved. %.1f minutes at 1x.", section.name, section.leader or "the gym", minutes)
        end
    elseif why == "box full" then
        summary = "Every PC box is full (or changing boxes didn't work) - a catch would have nowhere to go. Make room, then Start again."
    elseif ok then
        summary = string.format("Story stretch done - %d battles fought, %d run from, %.1f minutes at 1x.", fights, runs, minutes)
    elseif why == "shiny" then
        summary = "A SHINY and no way to catch it (no balls, or catching off) - stopped, it's all yours."
        -- (no client.pause() any more: data/supervisor.lua leaves the game as
        -- it is for its SHINY_WAIT_MINUTES, then recovers and goes on - a
        -- paused emulator was a stop nobody might come back to)
    elseif why == "stopped" then
        summary = string.format("Stopped with the Stop button (after %.1f minutes).", minutes)
    else
        summary = string.format("Stopped: %s (after %.1f minutes).", tostring(why), minutes)
    end
    say(summary)
    if #Story.unknown > 0 then say(string.format("%d question(s) had no rule and got NO - see the log.", #Story.unknown)) end
    for _ = 1, 2 do joypad.set({}); emu.frameadvance() end
    return ok, why, summary
end

return M
