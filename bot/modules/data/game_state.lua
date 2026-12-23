-- game_state.lua (lives in modules/data/)
-- What the game is up to right now, read from RAM: where the player is and
-- which way they face, whether they're mid-step, in a battle or a script,
-- the story so far (event flags, badges), money, the party's HP, the balls
-- in the bag, the time of day, and where the people on this map stand.
--
-- Crystal (English, 1.0 and 1.1 - same WRAM), from pokecrystal11.sym; English
-- Gold/Silver through M.use_gold_silver (below).
-- M.read8 reads a byte at a Game Boy address; a test can swap it for a fake.

local M = {}

-- 0xD000-0xDFFF is the Game Boy Color's switchable WRAM bank, and the game
-- switches it (battles do): read through the plain address and mid-battle
-- you get another bank's bytes (a map "128:0", the wrong DVs). The "WRAM"
-- memory domain is all the banks laid out flat - bank 1, where all of this
-- lives, at 0x1000 - so C000-DFFF are read from there, like the bot does.
local function has_domain(name)
    local ok, list = pcall(memory.getmemorydomainlist)
    if not ok then return false end
    if type(list) == "string" then
        for line in list:gmatch("[^\r\n]+") do if line == name then return true end end
    elseif type(list) == "table" then
        for _, d in pairs(list) do if d == name then return true end end
    end
    return false
end
-- Gold/Silver (English): the playthrough's modules keep Crystal's addresses,
-- and every read and write goes through M.gs_where - the same variable in
-- Gold/Silver's RAM (data/gs_wram.lua, built from both games' ram.asm).
-- A Crystal-only variable has no copy: it reads 0 and isn't written.
M.gs_where = nil
function M.use_gold_silver(on)
    if not on then M.gs_where = nil; return end
    local field = require("data.gs_wram")
    local fcache, bcache = {}, {}
    local function look(segs, cache, a)
        local hit = cache[a]
        if hit ~= nil then return hit or nil end
        local lo, hi = 1, #segs
        while lo < hi do
            local mid = (lo + hi + 1) // 2
            if segs[mid][1] <= a then lo = mid else hi = mid - 1 end
        end
        local s, g = segs[lo], false
        if s and s[1] <= a and a - s[1] < s[3] and s[2] >= 0 then g = s[2] + (a - s[1]) end
        cache[a] = g
        return g or nil
    end
    -- (Crystal's battle variables share their bytes with the Hall of Fame,
    -- the Pokegear, the slots...; Gold/Silver's don't: that stretch has a
    -- battle map, used while wBattleMode isn't 0 - read on Gold's own address)
    local blo, bhi, bmode = field.battle_lo, field.battle_hi, field.battle_mode
    M.gs_where = function(a)
        if type(a) ~= "number" then error("a RAM read without an address" .. debug.traceback("", 2):gsub("\n%s*", " | "), 2) end
        if not ((a >= 0xC000 and a < 0xE000) or (a >= 0xFF80 and a < 0xFFFF)) then return a end
        if field.battle and a >= blo and a < bhi and memory.readbyte(bmode - 0xC000, "WRAM") ~= 0 then
            return look(field.battle, bcache, a)
        end
        return look(field, fcache, a)
    end
end
if memory then
    local wram = has_domain("WRAM")
    local bus = has_domain("System Bus") and "System Bus" or nil
    -- Many reads of the same 256 bytes in one frame (the walker's looks at
    -- the party, the bag and the TMs before each step: hundreds of bytes,
    -- 4 us a call on the stream's VPS - 20 ms before every step after a
    -- battle, 2026-12-22) come from one read of the block. RAM changes only
    -- while a frame runs (Budget.tick is another one after it) or by
    -- M.write8, which drops its block.
    local okB, Budget = pcall(require, "data.frame_budget")
    if not okB or type(Budget) ~= "table" then Budget = {} end
    local bulk = wram and memory.read_bytes_as_binary_string ~= nil and memory.read_bytes_as_binary_string or nil
    local SINGLE = 4            -- (so many alone first: a block costs about as much as six)
    local blocks, asked, blockTick = {}, {}, nil
    M.read8 = function(a)
        if M.gs_where then a = M.gs_where(a); if a == nil then return 0 end end
        if wram and a >= 0xC000 and a < 0xE000 then
            local tick = Budget.tick
            if tick and bulk then
                if tick ~= blockTick then blocks, asked, blockTick = {}, {}, tick end
                local o = a - 0xC000
                local n = o >> 8
                local b = blocks[n]
                if b then return b:byte((o & 0xFF) + 1) end
                local k = (asked[n] or 0) + 1
                asked[n] = k
                if k > SINGLE then
                    local ok, s = pcall(bulk, n << 8, 256, "WRAM")
                    if ok and type(s) == "string" and #s == 256 then
                        blocks[n] = s
                        return s:byte((o & 0xFF) + 1)
                    end
                    bulk = nil
                end
            end
            return memory.readbyte(a - 0xC000, "WRAM")
        end
        return memory.readbyte(a, bus)
    end
    -- Only for contiguous fields. Keep translated reads on the scalar path
    -- if the endpoints don't describe the same span in Gold/Silver.
    function M.read_array(a, n)
        local read = memory.read_bytes_as_array or memory.readbyterange
        if not read then return end
        if M.gs_where then
            local first = M.gs_where(a)
            if not first or M.gs_where(a + n - 1) ~= first + n - 1 then return end
            a = first
        end
        local ram = wram and a >= 0xC000 and a + n <= 0xE000
        local ok, bytes = pcall(read, ram and a - 0xC000 or a, n, ram and "WRAM" or bus)
        if ok and type(bytes) == "table" then
            local base = bytes[0] ~= nil and 0 or 1
            if bytes[base] and bytes[base + n - 1] then return bytes, base end
        end
    end
    M.write8 = function(a, v)
        if M.gs_where then a = M.gs_where(a); if a == nil then return end end
        if wram and a >= 0xC000 and a < 0xE000 then
            blocks[(a - 0xC000) >> 8] = nil
            return memory.writebyte(a - 0xC000, v, "WRAM")
        end
        blocks = {}
        return memory.writebyte(a, v, bus)
    end
end

local A = {
    mapGroup = 0xDCB5, mapNumber = 0xDCB6, y = 0xDCB7, x = 0xDCB8,
    playerStruct = 0xD4D6,       -- object struct 0 (OBJECT_LENGTH 0x28 each, 13 of them)
    playerWalking = 0xD4DD,      -- 0xFF standing still; anything else mid-step
    playerDirection = 0xD4DE,    -- 0 down, 4 up, 8 left, 12 right
    playerState = 0xD95D,        -- 0 walking, 1 bike, 2 skating, 4 surfing
    mapObjects = 0xD71E,         -- 16 map objects, 16 bytes each (0 = the player)
    objectMasks = 0xD81E,        -- one per map object: 0 shown, 0xFF hidden
    eventFlags = 0xDA72,
    johtoBadges = 0xD857, kantoBadges = 0xD858,
    money = 0xD84E,              -- 3 bytes, big-endian
    partyCount = 0xDCD7, partyMon1 = 0xDCDF, partyMonLength = 0x30,
    numBalls = 0xD8D7, balls = 0xD8D8,
    timeOfDay = 0xD269,          -- 0 morning, 1 day, 2 night
    battleMode = 0xD22D,         -- 0 none, 1 wild, 2 trainer
    scriptMode = 0xD437,         -- nonzero while any script runs (a phone call too)
    scriptRunning = 0xD438,
    joypadDisable = 0xCFBE,
    mapStatus = 0xD432,          -- wMapStatus: 2 (MAPSTATUS_HANDLE) while the overworld runs
    hours = 0xFF94, minutes = 0xFF96, day = 0xD4CB,
}
M.ADDR = A

local OBJECT_LENGTH, NUM_OBJECT_STRUCTS = 0x28, 13
local MAPOBJECT_LENGTH, NUM_OBJECTS = 0x10, 16
local FACING = {[0] = "Down", [4] = "Up", [8] = "Left", [12] = "Right"}
M.TIMES = {[0] = "MORN", [1] = "DAY", [2] = "NITE"}

local function r(a) return M.read8(a) end
local function r16(a) return r(a) * 256 + r(a + 1) end   -- big-endian, as the game keeps HP

-- The map ("group:number", as world_data.lua keys them) and the step.
function M.where()
    return {map = r(A.mapGroup) .. ":" .. r(A.mapNumber), x = r(A.x), y = r(A.y)}
end

function M.facing() return FACING[r(A.playerDirection) & 0x0C] end
function M.moving() return r(A.playerWalking) ~= 0xFF end
-- A real step under way (not a bump, not a turn): from its first frame the
-- player's object has the tile it's going to (OBJECT_MAP_X/Y, +0x10/+0x11)
-- apart from the one it left (OBJECT_LAST_MAP_X/Y, +0x12/+0x13) - wX/YCoord
-- only change as the step ends.
function M.stepping()
    local s = A.playerStruct
    return r(s + 0x10) ~= r(s + 0x12) or r(s + 0x11) ~= r(s + 0x13)
end
function M.surfing() local s = r(A.playerState); return s == 4 or s == 8 end
function M.in_battle() return r(A.battleMode) ~= 0 end
-- The overworld running again (after a battle, a warp): wMapStatus HANDLE.
function M.overworld() return r(A.mapStatus) == 2 end
function M.script_running() return r(A.scriptMode) ~= 0 or r(A.scriptRunning) ~= 0 end
-- Turning on the spot from standing (a new way pressed): the game runs that
-- as a tiny script of its own - wScriptRunning = PLAYEREVENT_JOYCHANGEFACING
-- (9), ChangeDirectionScript, about 10 frames - so script_running() is true
-- through every turn. Not a script to wait out: hold the way and the step
-- follows straight after.
M.TURN_EVENT = 9
function M.turning_in_place() return r(A.scriptRunning) == M.TURN_EVENT end
-- A script that isn't just the player turning.
function M.real_script() return M.script_running() and not M.turning_in_place() end

-- Settled before a menu is opened from the overworld: standing still, no
-- battle, no script (a phone call too - wScriptMode), n frames in a row. A
-- step into grass starts its battle a moment after it lands - a Start
-- pressed then goes into the battle's text (the Route 35 replay, 2026-11-16:
-- "the Start menu didn't open", the Cut teach given up). nil when settled
-- (or after maxFrames of moving anyway); "battle" / "script" when one came.
-- A script counts only once it has run M.SETTLE_SCRIPT_GRACE frames: the
-- START menu's own script still ends a few frames after the menu closes
-- (StartMenu.ReturnEnd2 comes before CloseText and the script's end) - a
-- TM teach straight after a party reorder took that for a phone call, every
-- time (the s3 replays, 2026-11-16). A real call lasts far longer.
M.SETTLE_SCRIPT_GRACE = 60
function M.settle(n, maxFrames)
    n, maxFrames = n or 8, maxFrames or 240
    local still, scripted = 0, 0
    for _ = 1, maxFrames do
        if M.in_battle() then return "battle" end
        if M.real_script() then
            still, scripted = 0, scripted + 1
            if scripted >= M.SETTLE_SCRIPT_GRACE then return "script" end
        else
            scripted = 0
            if M.moving() then still = 0 else still = still + 1 end
            if still >= n then return nil end
        end
        emu.frameadvance()
    end
    return M.real_script() and "script" or nil
end

-- Whether event flag n (world_data.lua's flags table has them by name) is set.
function M.flag(n)
    return (r(A.eventFlags + n // 8) >> (n % 8)) & 1 == 1
end

-- A flag-by-name checker for world.route: flags = world_data.flags.
function M.flag_checker(flags)
    return function(name)
        local n = flags[name]
        return n ~= nil and M.flag(n)
    end
end

function M.badges()
    local b, n = r(A.johtoBadges), 0
    for i = 0, 7 do if (b >> i) & 1 == 1 then n = n + 1 end end
    return n, b
end

function M.money()
    return r(A.money) * 65536 + r(A.money + 1) * 256 + r(A.money + 2)
end

-- The party: {species, level, hp, maxHp, exp} each (exp: the party
-- struct's 3 bytes at +8, highest first).
function M.party()
    local out = {}
    local n = r(A.partyCount)
    if n > 6 then n = 0 end
    for i = 0, n - 1 do
        local base = A.partyMon1 + i * A.partyMonLength
        out[#out + 1] = {species = r(base), level = r(base + 0x1F),
            hp = r16(base + 0x22), maxHp = r16(base + 0x24),
            exp = r(base + 8) * 65536 + r(base + 9) * 256 + r(base + 10),
            -- (an egg: wPartySpecies, after the count, says EGG (FD))
            egg = r(A.partyCount + 1 + i) == 0xFD}
    end
    return out
end

-- EXP the party gained between two M.party() reads: each slot's rise
-- (an evolution keeps its EXP; a slot that went down - a swap - counts 0).
function M.exp_gained(before, after)
    local sum = 0
    for i, a in ipairs(after or {}) do
        local b = before and before[i]
        if b and a.exp and b.exp and a.exp > b.exp then sum = sum + (a.exp - b.exp) end
    end
    return sum
end

-- A party member's level with its EXP's fraction of the way to the next
-- (12.37: level 12, 37% of the way) - the game's CalcExpAtLevel, a*n^3/b +
-- c*n^2 + d*n - e by the species' growth rate (data/battle_data.lua).
function M.exact_level(sp, exp)
    local okD, D = pcall(require, "data.battle_data")
    local g = okD and D and D.growth and D.growth[sp]
    local r = g and D.growth_rates and D.growth_rates[g]
    if not r or not exp then return nil end
    local function at(n)
        if n <= 1 then return 0 end
        return math.max(0, (r[1] * n * n * n) // r[2] + r[3] * n * n + r[4] * n - r[5])
    end
    local n = 1
    while n < 100 and at(n + 1) <= exp do n = n + 1 end
    if n >= 100 then return 100 end
    local lo, hi = at(n), at(n + 1)
    return n + (hi > lo and (exp - lo) / (hi - lo) or 0)
end
-- The levels each party member gained between two M.party() reads: {{species,
-- levels}, ...}, only slots that went up (a swap or an egg: left out).
function M.levels_gained(before, after)
    local out = {}
    for i, a in ipairs(after or {}) do
        local b = before and before[i]
        if b and not a.egg and a.exp and b.exp and a.exp > b.exp then
            local l0, l1 = M.exact_level(b.species, b.exp), M.exact_level(a.species, a.exp)
            if l0 and l1 and l1 > l0 then out[#out + 1] = {a.species, l1 - l0} end
        end
    end
    return out
end

-- Fraction of the party's total HP left, 0 - 1 (nil with no party). Eggs
-- left out: the game gives one 0 HP and the nurse never heals it - Elm's
-- aide's Togepi egg made every Center visit look like a failed heal
-- (review, 2026-11-14).
function M.party_hp()
    local hp, max = 0, 0
    for _, p in ipairs(M.party()) do if not p.egg then hp = hp + p.hp; max = max + p.maxHp end end
    if max == 0 then return nil end
    return hp / max
end

-- Balls in the bag: {[item id] = count}, and the total.
function M.balls()
    local out, total = {}, 0
    local n = r(A.numBalls)
    if n > 12 then n = 0 end
    for i = 0, n - 1 do
        local id, qty = r(A.balls + i * 2), r(A.balls + i * 2 + 1)
        out[id] = (out[id] or 0) + qty
        total = total + qty
    end
    return out, total
end

function M.time_of_day() return M.TIMES[r(A.timeOfDay)] or "NITE" end
function M.clock() return r(A.day), r(A.hours), r(A.minutes) end

-- Where the people and things on this map are right now - the tiles they
-- stand on and the ones they're stepping from - as {["x,y"] = true}, for
-- world.route's `live`. Hidden ones (event flag, time of day) left out.
function M.people()
    local tiles = {}
    local function add(mx, my) tiles[(mx - 4) .. "," .. (my - 4)] = true end
    for i = 1, NUM_OBJECTS - 1 do
        local base = A.mapObjects + i * MAPOBJECT_LENGTH
        local sprite = r(base + 1)
        if sprite ~= 0 and r(A.objectMasks + i) == 0 then
            local struct = r(base)
            if struct ~= 0xFF and struct > 0 and struct < NUM_OBJECT_STRUCTS then
                -- On screen: where its object struct has it, and where it's coming from.
                local s = A.playerStruct + struct * OBJECT_LENGTH
                if r(s) ~= 0 then
                    add(r(s + 0x10), r(s + 0x11))
                    add(r(s + 0x12), r(s + 0x13))
                else
                    add(r(base + 3), r(base + 2))
                end
            else
                add(r(base + 3), r(base + 2))   -- off screen: where the map has it
            end
        end
    end
    return tiles
end

-- Where map object n (1-based, in the map's object_event order - world_data's
-- objs order) is now: x, y, and whether it's shown. On screen, from its
-- object struct (it may have walked); off screen, where the map has it.
function M.object_pos(n)
    local base = A.mapObjects + n * MAPOBJECT_LENGTH
    if r(base + 1) == 0 then return nil end
    local shown = r(A.objectMasks + n) == 0
    local struct = r(base)
    if struct ~= 0xFF and struct > 0 and struct < NUM_OBJECT_STRUCTS then
        local s = A.playerStruct + struct * OBJECT_LENGTH
        if r(s) ~= 0 then return r(s + 0x10) - 4, r(s + 0x11) - 4, shown end
    end
    return r(base + 3) - 4, r(base + 2) - 4, shown
end

-- The party's levels, in order.
function M.levels()
    local out = {}
    for _, p in ipairs(M.party()) do out[#out + 1] = p.level end
    return out
end

-- Everything above in one table, for the log and the overlay.
function M.snapshot()
    local w = M.where()
    local _, balls = M.balls()
    return {map = w.map, x = w.x, y = w.y, facing = M.facing(), money = M.money(), badges = M.badges(),
        balls = balls, hp = M.party_hp(), time = M.time_of_day(), battle = M.in_battle(), script = M.script_running()}
end

return M
