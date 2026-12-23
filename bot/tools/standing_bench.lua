-- standing_bench.lua - how long the player stands still while the bot
-- thinks, by situation:
-- hunting with runs, a catch -> save -> Center -> Mart -> PC -> back (and
-- the same with the party and the box full), a rotation switch, Joey's trip
-- from Route 46 and from Dark Cave, chat's switch, a restart. The real
-- hunt, walker, world and warm-up code on a stand-in game: steps take
-- their 16 frames; battles, the nurse, the Mart, the PC, the save and a
-- phone call hold the player as long as the game does - and every other
-- frame that passes is one the player stood for. "before the first step"
-- is the start-up's own thinking (the stream's maintenance card is still
-- on then - bot/launcher.lua); "standing" everything after it.
--
-- Thinking costs what it costs on the stream's VPS, not on this PC: the
-- clock here is the VPS's own measure, built from its logs - 0.25 ms more
-- for every tile a route search looks at (4506 moves in 1338 ms, 2137 in
-- 664, 17347 in 5753), 0.02 ms for every look at the clock and for
-- everything the game is asked (RAM, flags), and 0.03 ms for every 1000
-- Lua instructions (between the hours' split - 1500 rounds in 82 ms there,
-- a third of that - and 3x this PC's average) - against the 3 ms a frame
-- has. So the frames below are the VPS's, and the same on every run.
-- "long frames": frames in which the bot's own work took over 4.5 ms on
-- that clock while the player walked or the game held it - a late frame on
-- the stream (16.7 ms: 13 for the emulator) - and the longest.
-- "game reads": how often the bot asked the game for something (RAM, the
-- frame count - each a call into BizHawk) in such a frame: the average,
-- and the most in one frame.
-- Run from the repository root with the replay tests' Lua:
--   powershell -File replay\run_lua.ps1 -LuaDll "<BizHawk>\dll\lua54.dll"
--     -Script bot\tools\standing_bench.lua -Prelude "TMP=[[<a folder>]]"
-- BASE=[[<another checkout>/bot/modules]] in the prelude measures that code
-- instead (the table's "before"). ONLY=[[name]]: one situation. VERBOSE=true:
-- every line the bot says, with its frame. DETAIL=true: who let frames
-- pass. ROUTES=true: every way between maps asked for on the spot.
-- READS=true: who asked the game the most in the busiest frame.
-- SLICES=true: the background slices that took over 4.5 ms on that clock,
-- by where they began and ended, and where they spent it.
-- REAL=true: this PC's own clock instead (3 ms a frame, as in BizHawk here)
-- - "long frames" are then the ones over 10 ms of real time: work with no
-- look at the clock in it, whatever it costs (the replay tests' SLOW lines).
local MODULES = BASE or "bot/modules"
package.path = MODULES .. "/?.lua;" .. package.path
local TMPDIR = (TMP or os.getenv("TEMP") or "."):gsub("\\", "/")
local realTime, realClock = os.time, os.clock
local MOVE_MS, LOOK_MS, READ_MS, KILO_MS, BUDGET_MS = 0.25, 0.02, 0.02, 0.03, 3
local LONG_MS = 4.5
local vclock = 0
local function tick() vclock = vclock + KILO_MS / 1000 end
if REAL then
    MOVE_MS, LOOK_MS, READ_MS, KILO_MS, LONG_MS = 0, 0, 0, 0, 10
else
    os.clock = function()
        vclock = vclock + LOOK_MS / 1000
        return vclock
    end
    -- (plain Lua work: every 1000 VM instructions - a coroutine takes the hook
    -- over from the thread that makes it)
    debug.sethook(tick, "", 1000)
end
-- (the clock the frames are measured with)
local function clockNow() return REAL and realClock() or vclock end

local RELOAD = {"data.world", "data.walker", "data.hunt", "data.warmup", "data.frame_budget", "data.items", "data.joey",
    "data.goals", "data.collection", "data.hunt_planner", "data.walk_loop", "data.family", "data.fighter", "data.sweet_spot",
    "data.mart", "data.paths", "data.joey_stats", "data.pc", "data.no_phone"}
local worldData, battleData, sections

-- SLICES: every coroutine.resume timed (the VPS's clock, below).
local sliceWho, resume0 = {}, coroutine.resume
if SLICES then
    local lastAt = setmetatable({}, {__mode = "k"})
    local function where(co)
        local out = {}
        for lv = 0, 12 do
            local i = debug.getinfo(co, lv, "Sl")
            if not i then break end
            local src = i.short_src:match("([%w_]+)%.lua$")
            if src and src ~= "frame_budget" then out[#out + 1] = src .. ":" .. tostring(i.currentline) end
            if #out >= 4 then break end
        end
        return table.concat(out, " < ")
    end
    -- (and where a long slice spent its time: a sample every 1000 VM instructions)
    local hooked, cur = setmetatable({}, {__mode = "k"}), {}
    local function sample()
        tick()
        local i = debug.getinfo(2, "Sl")
        if i then
            local k = (i.short_src:match("([%w_]+)%.lua$") or i.short_src) .. ":" .. tostring(i.currentline)
            cur[k] = (cur[k] or 0) + 1
        end
    end
    sliceSamples = {}
    coroutine.resume = function(co, ...)
        if not hooked[co] then hooked[co] = true; debug.sethook(co, sample, "", 1000) end
        cur = {}
        local t0 = clockNow()
        local r = table.pack(resume0(co, ...))
        local took = clockNow() - t0
        local dead = coroutine.status(co) == "dead"
        local now = dead and "(done)" or where(co)
        if took >= LONG_MS / 1000 then
            local k = string.format("%s  ->  %s", lastAt[co] or "(start)", now)
            local e = sliceWho[k] or {n = 0, max = 0}
            sliceWho[k] = e
            e.n, e.max = e.n + 1, math.max(e.max, took)
            for line, n in pairs(cur) do sliceSamples[line] = (sliceSamples[line] or 0) + n end
        end
        if not dead then lastAt[co] = now end
        return table.unpack(r, 1, r.n)
    end
end

local function scenario(name, cfg)
    for _, m in ipairs(RELOAD) do package.loaded[m] = nil end
    local lines = {}
    package.loaded["data.paths"] = {log_path = function(n) return TMPDIR .. "/standing_bench_" .. n end}
    os.remove(TMPDIR .. "/standing_bench_standstill.txt")
    package.loaded["data.joey_stats"] = {record = function() return "Joey paid." end}
    package.loaded["data.pc"] = {PC_TILE = 0x93}
    worldData = worldData or require("data.world_data")
    battleData = battleData or require("data.battle_data")
    sections = sections or require("data.sections")

    local sim = {frame = 0, mode = nil, standing = 0, seg = "the start", segs = {}, order = {}, steps = 0, wild = 0,
        battles = 0, flags = {EVENT_ROUTE_30_BATTLE = true}, ram = {[0xDC7C] = 15, [0xDCD7] = cfg.party or 0}, money = 3000, balls = 99,
        party = {{species = 12, hp = 50, maxhp = 50, status = 0}}, caught = false, facing = "Down",
        clock = cfg.clock or 5 * 60, time0 = 1000000, said = {}, firstStep = nil, standingAtFirstStep = 0, marks = {}}
    local B
    local lastReal = clockNow()
    sim.slow, sim.longest, sim.slowWho = 0, 0, {}
    sim.io, sim.ioSum, sim.ioMax, sim.ioFrames = 0, 0, 0, 0
    emu = {
        framecount = function() sim.io = sim.io + 1; vclock = vclock + READ_MS / 1000; return sim.frame end,
        frameadvance = function()
            if sim.firstStep and sim.mode ~= nil then
                sim.ioSum, sim.ioFrames = sim.ioSum + sim.io, sim.ioFrames + 1
                if sim.io > sim.ioMax then sim.ioMax, sim.ioWorst = sim.io, sim.ioWho end
            end
            sim.io, sim.ioWho = 0, READS and {} or nil
            -- (the VPS's time since the last frame: the bot's own work)
            local took = clockNow() - lastReal
            if sim.firstStep and sim.mode ~= nil then
                if took > sim.longest then sim.longest = took end
                if took > LONG_MS / 1000 then
                    sim.slow = sim.slow + 1
                    if DETAIL then
                        local names = {}
                        for lv = 2, 12 do
                            local i = debug.getinfo(lv, "Sn")
                            if not i then break end
                            local src = i.short_src:match("([%w_]+)%.lua$")
                            if src and src ~= "standing_bench" then names[#names + 1] = src .. ":" .. tostring(i.name or i.linedefined) end
                            if #names >= 3 then break end
                        end
                        local k = string.format("%s (after \"%s\")", table.concat(names, " < "), sim.seg:sub(1, 40))
                        sim.slowWho[k] = (sim.slowWho[k] or 0) + 1
                    end
                end
            end
            sim.frame = sim.frame + 1
            if sim.mode == nil then
                sim.standing = sim.standing + 1
                if not sim.segs[sim.seg] then sim.order[#sim.order + 1] = sim.seg end
                sim.segs[sim.seg] = (sim.segs[sim.seg] or 0) + 1
                -- (DETAIL: who let the frame pass - the bot's own functions on the stack)
                if DETAIL and sim.firstStep then
                    local names = {}
                    for lv = 2, 14 do
                        local i = debug.getinfo(lv, "Sn")
                        if not i then break end
                        local src = i.short_src:match("([%w_]+)%.lua$")
                        if src and src ~= "frame_budget" and src ~= "standing_bench" then names[#names + 1] = src .. ":" .. tostring(i.name or i.linedefined) end
                        if #names >= 4 then break end
                    end
                    local k = table.concat(names, " < ")
                    sim.who = sim.who or {}
                    sim.who[k] = (sim.who[k] or 0) + 1
                end
            end
            B.mark()
            lastReal = clockNow()
        end,
    }
    joypad = {set = function() end}
    os.time = function() return sim.time0 + (sim.hours or 0) * 3600 + sim.frame // 60 end
    local function locked(frames)
        local was = sim.mode
        sim.mode = "locked"
        for _ = 1, frames do emu.frameadvance() end
        sim.mode = was
    end
    local function minutes() return (sim.clock + sim.frame / 3600) % 1440 end

    -- The save's boxes: 19 Pidgey in the current one, 20 once the shiny is in.
    local C = require("data.collection")
    local bytes = {20}
    for i = 2, C.BOX_BYTES do bytes[i] = 0 end
    for i = 1, 20 do bytes[i + 1], bytes[23 + 32 * (i - 1)] = 16, 16 end
    bytes[22] = 255
    local raw = string.char(table.unpack(bytes, 1, C.BOX_BYTES))
    local partial = string.char(19) .. raw:sub(2, 20) .. string.char(255) .. raw:sub(22)
    local dv = 23 + 32 * 19 + 21
    local shinyBox = raw:sub(1, dv - 1) .. string.char(42, 170) .. raw:sub(dv + 2)
    local active = 0x2D10
    memory = {
        -- (the current box's count: 19, 20 with the shiny in - none once the PC changed to a new box)
        readbyte = function() sim.io = sim.io + 1; vclock = vclock + READ_MS / 1000; return sim.newBox and 0 or sim.caught and 20 or 19 end,
        getmemorydomainlist = function() return {"CartRAM"} end,
        read_bytes_as_binary_string = function(off)
            sim.io = sim.io + 1
            vclock = vclock + READ_MS / 1000
            if off == active then return sim.caught and shinyBox or partial end
            return raw
        end,
        hash_region = function(off, size, domain)
            sim.io = sim.io + 1
            vclock = vclock + READ_MS / 1000
            if domain == "WRAM" then return "flags" .. tostring(sim.epoch or 0) end
            if off == active then return sim.caught and "full" or "partial" end
            return "stable"
        end,
    }

    local World = require("data.world")
    World.load(worldData)
    local looked = 0
    do
        local moves = World.moves
        World.moves = function(...)
            looked = looked + 1
            vclock = vclock + MOVE_MS / 1000
            return moves(...)
        end
    end
    if ROUTES then
        -- (ROUTES: every way between maps asked for on the spot - not by a background plan)
        local route = World.route
        World.route = function(start, goal, o)
            local n = looked
            local before = n
            n = nil
            local path, why = route(start, goal, o)
            local Bud = package.loaded["data.frame_budget"]
            if start.map ~= goal.map and not (Bud and Bud.worker) and sim.firstStep then
                print(string.format("%7d route %s %d,%d %s -> %s: %s, %d moves looked at", sim.frame, World.map(start.map).name, start.x, start.y,
                    tostring(start.face), World.map(goal.map).name, path and (#path .. " steps") or tostring(why), looked - before))
            end
            return path, why
        end
    end
    local function key(n) return assert(World.key_of(n), n) end
    -- (READS: who asked, in the frame with the most)
    local function asked(reads)
        sim.io = sim.io + reads
        vclock = vclock + reads * READ_MS / 1000
        if sim.ioWho then
            local names = {}
            for lv = 3, 9 do
                local i = debug.getinfo(lv, "Sl")
                if not i then break end
                local src = i.short_src:match("([%w_]+)%.lua$")
                if src and src ~= "standing_bench" then names[#names + 1] = src .. ":" .. tostring(i.currentline) end
                if #names >= 4 then break end
            end
            local k = table.concat(names, " < ")
            sim.ioWho[k] = (sim.ioWho[k] or 0) + reads
        end
    end
    local function flag(n) asked(1); return sim.flags[n] == true end
    local pos = {map = key(cfg.start[1]), x = cfg.start[2], y = cfg.start[3]}
    local State = {
        where = function() return {map = pos.map, x = pos.x, y = pos.y} end,
        facing = function() return sim.facing end,
        in_battle = function() return sim.inBattle == true end,
        script_running = function() return sim.script ~= nil end,
        surfing = function() return false end,
        people = function() return {} end,
        flag_checker = function() return flag end,
        flag = function() return false end,
        badges = function() return 0, 0 end,
        read8 = function(a) return sim.ram[a] or 0 end,
        balls = function() return {[5] = sim.balls}, sim.balls end,
        money = function() return sim.money end,
        party = function() return {} end,
        party_hp = function() return 1 end,
        time_of_day = function()
            local h = minutes() // 60
            return (h >= 4 and h < 10) and "MORN" or (h >= 10 and h < 18) and "DAY" or "NITE"
        end,
        clock = function() local m = minutes(); return 1, math.floor(m // 60), math.floor(m % 60) end,
    }
    -- (what each costs the real game_state: its RAM reads)
    for name, reads in pairs({where = 3, facing = 1, in_battle = 1, script_running = 1, surfing = 1, badges = 2, read8 = 1,
        balls = 4, money = 3, time_of_day = 1, clock = 3}) do
        local fn = State[name]
        State[name] = function(...) asked(reads); return fn(...) end
    end
    B = require("data.frame_budget")
    B.BUDGET = BUDGET_MS / 1000
    local Warmup = require("data.warmup")
    local Walker = require("data.walker")
    local Goals = require("data.goals")
    local Hunt = require("data.hunt")
    local Items = require("data.items")
    local Joey = require("data.joey")
    local function say(t)
        t = tostring(t)
        sim.said[#sim.said + 1] = t
        sim.seg = t:sub(1, 70)
        if VERBOSE then print(string.format("%7d %s", sim.frame, t)) end
        if cfg.on_say then cfg.on_say(sim, t) end
    end
    C.setup(State, battleData.charmap)
    require("data.family").setup(battleData.evos)
    Goals.setup(battleData)
    local section = sections[1]

    local mart = {RULES = {minBalls = 10, floor = 500}, ball_price = function() return 200 end,
        wants = function() return sim.shop and {{5, 10}} or nil end,
        describe = function() return "10 Poke Balls" end,
        buy = function()
            locked(600)
            sim.shop, sim.balls = false, 99
            return {{5, 10}}
        end}
    local function pc_spots(centerKey)
        local m, spots = World.map(centerKey), {}
        for y = 0, m.h * 2 - 1 do for x = 0, m.w * 2 - 1 do
            if World.coll(centerKey, x, y) == 0x93 then
                for _, s in ipairs(World.talk_spots(centerKey, x, y)) do spots[#spots + 1] = s end
            end
        end end
        return spots
    end
    local teamer = {manage = function(centerKey, opts)
        if not sim.pcJob then return nil end
        say("To the PC: put away the new one.")
        local ok, stop = Walker.go({map = centerKey, tiles = pc_spots(centerKey)}, opts)
        if not ok then return stop end
        locked(900)
        sim.pcJob = false
        -- (party and box were full: a box with room now)
        if cfg.party == 6 then sim.newBox = true end
        return nil
    end}
    local bag = {party = function() return sim.party end, lead = function() return 1 end,
        name_of = function() return "Butterfree" end, status_name = function() return "fine" end,
        has_heals = function() return false end}
    Walker.setup(World, State, {waiting = function() return false end}, {RegisterROMHook = function() end}, function() end, nil, bag, mart, teamer)
    Walker.talk_to_nurse = function()
        locked(420)
        for _, p in ipairs(sim.party) do p.hp = p.maxhp end
        return true
    end
    Walker.face = function(dir) sim.facing = dir; locked(2); return true end
    Walker.on_walk = function()
        if sim.saveDue and not sim.inBattle then
            sim.saveDue = false
            say("A needed shiny is in - saving the game.")
            locked(480)
        end
    end
    -- The walker's own moves: a step's 16 frames (the hunt's thinking gets
    -- its slices from the third on, as in the game), a door's fade; battles
    -- and calls start as a step ends.
    local function stub(name, fn)
        for i = 1, 200 do
            local n = debug.getupvalue(Walker.go, i)
            if n == nil then break end
            if n == name then debug.setupvalue(Walker.go, i, fn); return end
        end
        error("no upvalue " .. name)
    end
    stub("data_matches", function() return true end)
    stub("do_move", function(mv, nextMv, more, onMoving)
        if sim.battle or sim.script then return "interrupted" end
        local frames = (mv.kind == "warp" or mv.kind == "carpet") and 70 or mv.kind == "jump" and 32 or 16
        sim.mode = "move"
        for f = 1, frames do
            if f > 2 and onMoving then onMoving() end
            emu.frameadvance()
        end
        sim.mode = nil
        pos = {map = mv.map, x = mv.x, y = mv.y}
        sim.facing = mv.dir
        sim.steps = sim.steps + 1
        if not sim.firstStep then sim.firstStep, sim.standingAtFirstStep = sim.frame, sim.standing end
        local c = World.coll(mv.map, mv.x, mv.y)
        local env = World.map(mv.map).env
        if cfg.wild and (World.GRASS[c] or ((env == "CAVE" or env == "DUNGEON") and c == 0)) then
            sim.wild = sim.wild + 1
            if sim.wild % cfg.wild == 0 then
                sim.battles = sim.battles + 1
                sim.battle = (cfg.shiny == sim.battles) and "shiny" or "run"
            end
        end
        if cfg.after_step then cfg.after_step(sim, pos, World, Hunt) end
        return "ok"
    end)
    stub("interruptions", function(opts)
        local Warm = package.loaded["data.warmup"]
        if sim.battle then
            local kind = sim.battle
            sim.inBattle, sim.mode = true, "locked"
            if kind == "run" then
                -- (the opening up to the menu: the warm-up's slices, every third frame - walker.run_from_wild)
                for f = 1, 180 do
                    if f % 3 == 0 and Warm then Warm.step(false) end
                    emu.frameadvance()
                end
                for _ = 1, 480 do emu.frameadvance() end
                sim.battle, sim.inBattle, sim.mode = nil, false, nil
                Walker.battles = (Walker.battles or 0) + 1
                if opts.on_battle_over then opts.on_battle_over(16, 5) end
            else
                -- (a shiny: nothing but the battle until it's caught; then the texts - fighter.warm_text)
                for _ = 1, 1440 do emu.frameadvance() end
                sim.caught = true
                for _ = 1, 300 do
                    if Warm then Warm.step(true) end
                    emu.frameadvance()
                end
                sim.battle, sim.inBattle, sim.mode = nil, false, nil
                Walker.battles = (Walker.battles or 0) + 1
                sim.party[1].hp = 44
                sim.pcJob, sim.shop = true, true
                say("Caught the shiny Pidgey!")
                if opts.on_shiny then opts.on_shiny(16, 5, true) end
            end
        elseif sim.script == "call" then
            sim.mode = "locked"
            if Warm then Warm.begin_call() end
            -- (a call pressed through: under three seconds)
            for _ = 1, 170 do
                if Warm and B.enabled then Warm.step(false, "Joey") end
                emu.frameadvance()
            end
            sim.ram[0xDC4C] = 0x40
            sim.script, sim.mode = nil, nil
        end
        return nil
    end)

    -- What lies about: only what the game's own state would still have -
    -- every item and gift that can be walked to is taken (its flag set),
    -- the ones behind water, rocks and later badges are left.
    for n = 0, 56 do sim.ram[0xD859 + n] = 1 end
    Items.setup(World, State, Walker, {talk_to = function() return false, "nobody" end}, battleData, function() end)
    do
        local home = {map = key(World.HOME.name), x = World.HOME.x, y = World.HOME.y}
        local take = {}
        for k in pairs(World.data.maps) do
            local set
            for _, e in ipairs(Items.left_on(k, flag)) do
                set = set or World.reachable(k, flag, {from = {home}})
                for _, t in ipairs(World.talk_spots(e.map, e.x, e.y)) do
                    if set[t[1] .. "," .. t[2]] and e.flag and e.flag ~= "" then take[e.flag] = true end
                end
            end
        end
        for f in pairs(take) do sim.flags[f] = true end
        sim.epoch = 1
    end
    Walker.pickup = function(o) return Items.near({say = say}) end
    if Items.survey then Walker.pickup_ahead = function(map, x, y) return Items.survey(map, x, y) end end

    Joey.setup(State, World, Walker, {talk_to = function(mapName, script, opts)
        local ok, why = Walker.go_talk(key(mapName), 2, 28, opts)
        if not ok then return false, why end
        locked(900)
        sim.money, sim.ram[0xDC4C] = sim.money + 64, 0
        if cfg.joey_hurts then sim.party[1].hp = 40 end
        return true
    end}, mart, function() end)
    Hunt.setup(World, State, Walker, Goals, C, function() end)
    Hunt.joey = Joey
    Hunt.rotation_items = Items
    local opts
    Hunt.errand = function()
        local eo = {}
        for k, v in pairs(opts) do eo[k] = v end
        return Items.errand(eo)
    end
    -- (the party order at a new spot: who leads changes - the party menu, a few seconds of the game's own)
    local led
    Hunt.lead_for = function(list, spot)
        local was = led
        led = spot and spot.id
        return was ~= nil and was ~= led
    end
    Hunt.training = {next = function() return nil end, front = function() end, restore = function() end,
        ensure_order = function()
            if sim.ordered ~= led then
                sim.ordered = led
                say("Putting the hunting order back - Butterfree in front.")
                locked(240)
            end
        end}
    -- Where it hunts: the spot this situation is about, by time of day -
    -- the plan itself (the hours, the roll) worked out as always.
    local choose = Hunt.choose
    Hunt.choose = function(sec, plan, time, stay, skip)
        local _, scored, _, r = choose(sec, plan, time, stay, skip)
        local want = stay or cfg.spots[time]
        for _, e in ipairs(scored) do
            if e.id == want and e.time == time then return e, scored, nil, r end
        end
        error("no spot " .. tostring(want) .. " at " .. tostring(time))
    end
    local phase
    opts = {say = say, should_stop = function() return cfg.stop(sim, pos, World) end,
        on_phase = function(n)
            if phase and n > phase then sim.saveDue = true end
            phase = n
        end}
    math.randomseed(745)
    B.start()
    sim.pos = function() return pos end
    local ok, a, b = pcall(Hunt.run, section, opts)
    B.enabled = false
    if B.stop then pcall(B.stop) end
    os.time = realTime
    if not ok then error(name .. ": " .. tostring(a), 0) end
    if b ~= "stopped" then error(name .. ": the hunt ended with " .. tostring(a) .. ", " .. tostring(b), 0) end
    -- The UNPLANNED lines (the old code: every standstill line it wrote).
    local f = io.open(TMPDIR .. "/standing_bench_standstill.txt", "r")
    if f then
        for line in f:lines() do lines[#lines + 1] = line end
        f:close()
    end
    os.remove(TMPDIR .. "/standing_bench_standstill.txt")
    local before = sim.standingAtFirstStep
    local out = {name = name, card = before, standing = sim.standing - before, lines = #lines, frames = sim.frame, steps = sim.steps,
        battles = sim.battles, fallbacks = Hunt.planFallbacks or 0, where = {}, text = lines,
        slow = sim.slow, longest = sim.longest * 1000, io = sim.ioSum / math.max(1, sim.ioFrames), ioMax = sim.ioMax}
    for k, n in pairs(sim.slowWho) do out.where[#out.where + 1] = string.format("%d long frames in %s", n, k) end
    do
        local list = {}
        for k, n in pairs(sim.ioWorst or {}) do list[#list + 1] = {k = k, n = n} end
        table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end; return a.k < b.k end)
        for i = 1, math.min(#list, 6) do out.where[#out.where + 1] = string.format("%d game reads in the busiest frame by %s", list[i].n, list[i].k) end
    end
    if World.plan_stats then
        local st = World.plan_stats()
        collectgarbage()
        out.where[#out.where + 1] = string.format("kept: %d flows, %d legs, %d trips, %d other routes; Lua memory %.1f MB", st.flows, st.legs, st.trips,
            st.routes, collectgarbage("count") / 1024)
    end
    for _, seg in ipairs(sim.order) do
        out.where[#out.where + 1] = string.format("%d after \"%s\"", sim.segs[seg], seg)
    end
    for k, n in pairs(sim.who or {}) do out.where[#out.where + 1] = string.format("%d in %s", n, k) end
    return out
end

local function on(World, pos, name) return World.map(pos.map).name == name end
-- Each situation: where it starts, the spots by time of day, wild battles
-- every `wild` steps on wild tiles, and when it's over.
local SITUATIONS = {
    {"hunting with runs", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 5 * 60, wild = 10,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        stop = function(sim) return sim.frame > 10 * 3600 end}},
    {"catch, save, Center, Mart, PC, back", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 5 * 60, wild = 10, shiny = 6,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        after_step = function(sim, pos, World)
            if sim.back == nil and sim.caught and not sim.pcJob and not sim.shop and on(World, pos, "DarkCaveVioletEntrance") then sim.back = sim.steps end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 40) or sim.frame > 40 * 3600 end}},
    {"a catch that fills the box", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 5 * 60, wild = 10, shiny = 6, party = 6,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        after_step = function(sim, pos, World)
            if sim.back == nil and sim.caught and not sim.pcJob and not sim.shop and on(World, pos, "DarkCaveVioletEntrance") then sim.back = sim.steps end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 40) or sim.frame > 40 * 3600 end}},
    {"rotation switch", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 9 * 60 + 52, wild = 10,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        after_step = function(sim, pos, World)
            -- (it has hunted here for hours when the time of day turns: what
            -- the last look for TMs left alone is looked at again by then)
            if not sim.hours and sim.frame > 2 * 3600 then sim.hours = 4 end
            if sim.back == nil and sim.frame > 8 * 3600 and on(World, pos, "Route30") then
                local c = World.coll(pos.map, pos.x, pos.y)
                if World.GRASS[c] then sim.back = sim.steps end
            end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 40) or sim.frame > 40 * 3600 end}},
    {"Joey from Route 46", {start = {"Route46", 7, 25}, clock = 12 * 60, wild = 10,
        spots = {morn = "ROUTE_46", day = "ROUTE_46", nite = "ROUTE_46"},
        after_step = function(sim, pos, World)
            if not sim.called and sim.frame > 3 * 3600 and on(World, pos, "Route46") and not sim.battle then
                sim.called, sim.script = true, "call"
            end
            if sim.called and sim.back == nil and sim.money > 3000 and on(World, pos, "Route46") then sim.back = sim.steps end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 40) or sim.frame > 40 * 3600 end}},
    {"Joey from Dark Cave", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 5 * 60, wild = 10,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        after_step = function(sim, pos, World)
            -- (no calls in the cave: he's ready from a call it took outside)
            if not sim.called and sim.frame > 3 * 3600 then sim.called = true; sim.ram[0xDC4C] = 0x40 end
            if sim.called and sim.back == nil and sim.money > 3000 and on(World, pos, "DarkCaveVioletEntrance") then sim.back = sim.steps end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 40) or sim.frame > 40 * 3600 end}},
    {"chat switches the spot", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 5 * 60, wild = 10,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        after_step = function(sim, pos, World, Hunt)
            if not sim.voted and sim.frame > 8 * 3600 and Hunt.switch_info and Hunt.switch_info.can and Hunt.switch_info.options[1] then
                sim.voted = true
                Hunt.switch_want = {id = Hunt.switch_info.options[1].id, done = function() end}
            end
            if sim.voted and sim.back == nil and not on(World, pos, "DarkCaveVioletEntrance") then
                local c = World.coll(pos.map, pos.x, pos.y)
                local env = World.map(pos.map).env
                if World.GRASS[c] or ((env == "CAVE" or env == "DUNGEON") and c == 0) then sim.back = sim.steps end
            end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 60) or sim.frame > 40 * 3600 end}},
    -- (on its way back from Joey when the vote comes: it turns to chat's spot
    -- there and then - never on to the old one first)
    {"chat votes on the way back", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 5 * 60, wild = 10,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        after_step = function(sim, pos, World, Hunt)
            if not sim.called and sim.frame > 3 * 3600 then sim.called = true; sim.ram[0xDC4C] = 0x40 end
            if sim.called and not sim.voted and sim.money > 3000 and on(World, pos, "Route31") then
                for _, o in ipairs(Hunt.switch_info and Hunt.switch_info.options or {}) do
                    if o.id == "ROUTE_46" then
                        sim.voted = true
                        Hunt.switch_want = {id = o.id, done = function() sim.answered = sim.steps end}
                    end
                end
            end
            if sim.answered then
                if on(World, pos, "DarkCaveVioletEntrance") then error("walked back to the old spot after the vote") end
                if sim.back == nil and on(World, pos, "Route46") and World.GRASS[World.coll(pos.map, pos.x, pos.y)] then sim.back = sim.steps end
            end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 60) or sim.frame > 40 * 3600 end}},
    {"restart at the spot", {start = {"DarkCaveVioletEntrance", 3, 13}, clock = 5 * 60, wild = 10,
        spots = {morn = "DARK_CAVE_VIOLET_ENTRANCE", day = "ROUTE_30", nite = "SPROUT_TOWER_2F"},
        stop = function(sim) return sim.steps > 60 end}},
    {"restart away from the spot", {start = {"Route46", 7, 25}, clock = 20 * 60, wild = 10,
        spots = {morn = "ROUTE_46", day = "ROUTE_46", nite = "DARK_CAVE_VIOLET_ENTRANCE"},
        after_step = function(sim, pos, World)
            if sim.back == nil and on(World, pos, "DarkCaveVioletEntrance") then sim.back = sim.steps end
        end,
        stop = function(sim) return (sim.back and sim.steps > sim.back + 40) or sim.frame > 40 * 3600 end}},
}

print(string.format("standing_bench: %s - the VPS's clock: %.2f ms a tile looked at, %.2f ms a look at the clock or the game, %.2f ms a 1000 instructions; %d ms a frame",
    BASE and ("BASE " .. BASE) or "this checkout", MOVE_MS, LOOK_MS, KILO_MS, BUDGET_MS))
print(string.format("%-38s %10s %9s %10s %7s %8s %7s %8s %11s", "situation", "standing", "UNPLANNED", "before the", "game", "plan", "long", "longest", "game reads"))
print(string.format("%-38s %10s %9s %10s %7s %8s %7s %8s %11s", "", "frames", "lines", "first step", "minutes", "fallbacks", "frames", "ms", "avg / most"))
local total, totalLines, results = 0, 0, {}
for _, s in ipairs(SITUATIONS) do
    if not ONLY or ONLY == s[1] then
        local t0 = realClock()
        local r = scenario(s[1], s[2])
        results[#results + 1] = r
        total, totalLines = total + r.standing, totalLines + r.lines
        print(string.format("%-38s %10d %9d %10d %7.1f %8d %7d %8.2f %5.1f / %-4d", r.name, r.standing, r.lines, r.card, r.frames / 3600, r.fallbacks,
            r.slow, r.longest, r.io, r.ioMax))
    end
end
print(string.format("%-38s %10d %9d", "all", total, totalLines))
os.clock = realClock
debug.sethook()
coroutine.resume = resume0
if SLICES then
    print("")
    print("Background slices over " .. LONG_MS .. " ms (the VPS's clock): count, longest, from -> to")
    local list = {}
    for k, e in pairs(sliceWho) do list[#list + 1] = {k = k, n = e.n, max = e.max} end
    table.sort(list, function(a, b) if a.max ~= b.max then return a.max > b.max end; return a.k < b.k end)
    for i = 1, math.min(#list, 40) do print(string.format("  %4d  %5.1f ms  %s", list[i].n, list[i].max * 1000, list[i].k)) end
    print("Where those slices spent their time (samples, a line):")
    local lines = {}
    for k, n in pairs(sliceSamples) do lines[#lines + 1] = {k = k, n = n} end
    table.sort(lines, function(a, b) if a.n ~= b.n then return a.n > b.n end; return a.k < b.k end)
    for i = 1, math.min(#lines, 30) do print(string.format("  %6d  %s", lines[i].n, lines[i].k)) end
end
print("")
print("Where it stood (frames, and the bot's last line before them):")
for _, r in ipairs(results) do
    print("  " .. r.name .. ":")
    for _, w in ipairs(r.where) do print("    " .. w) end
    for _, l in ipairs(r.text) do print("    | " .. l) end
end
return "standing frames " .. total .. ", UNPLANNED lines " .. totalLines
