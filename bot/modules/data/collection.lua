-- collection.lua (lives in modules/data/)
-- Everything the player owns: the party (WRAM) and the 14 PC boxes (the
-- cartridge's save RAM - BizHawk's "CartRAM" memory domain). For the team
-- planner (data/team.lua): who's where, which are shiny, which is the
-- starter.
--
-- Where things are (pokecrystal11.sym, ram/sram.asm):
--   party:           wPartyCount D:CDD7, species list, 6 x 48-byte party_structs at DCDF
--   the current box: sBox, SRAM bank 1 at $AD10 (the game works on it there)
--   boxes 1-7:       SRAM bank 2 from $A000, 8-14: bank 3 from $A000, $450 bytes each
--                    (the numbered copy of the current box is out of date - it's
--                    written back when you change boxes, which saves the game)
--   wCurBox D:B72    the current box, 0-13
-- A box: count, species list (21), 20 x 32-byte box_structs, OT names (20 x
-- 11), nicknames (20 x 11). A party_struct starts with the same 32 bytes.
-- Each mon's 32 bytes: species 0, item 1, moves 2-5, OT ID 6-7, exp 8-10,
-- stat exp 11-20, DVs 21-22, PP 23-26, happiness 27, pokerus 28, caught
-- data 29-30, level 31.
--
-- M.readSram (an SRAM offset -> byte) and State.read8 can be swapped for
-- fakes in tests.

local M = {}
-- (long thinking lets frames pass - no stutter at 1x; data/frame_budget.lua)
local okBudget, Budget = pcall(require, "data.frame_budget")
if not okBudget then Budget = {check = function() end} end

local State
local charmap = {}

local A = {
    partyCount = 0xDCD7, partySpecies = 0xDCD8, party = 0xDCDF, partyLen = 0x30,
    partyNicknames = 0xDE41,     -- wPartyMonNicknames (6 x 11)
    curBox = 0xDB72, playerId = 0xD47B,
}
local BOX_LENGTH, MONS_PER_BOX, BOXMON = 0x450, 20, 32
local EGG = 0xFD

-- SRAM offset of a box: bank * $2000 + (address - $A000).
-- (Gold/Silver: sBox at $AD6C, the box banks as in Crystal - pokegold ram/sram.asm)
local CUR_BOX = 1 * 0x2000 + (0xAD10 - 0xA000)
local CUR_BOX_GS = 1 * 0x2000 + (0xAD6C - 0xA000)
local function box_offset(n)   -- n = 1..14
    if n <= 7 then return 2 * 0x2000 + (n - 1) * BOX_LENGTH end
    return 3 * 0x2000 + (n - 8) * BOX_LENGTH
end

function M.setup(state, map)
    State = state
    charmap = map or {}
    if memory and not M.readSram then
        -- (the save RAM's domain name depends on BizHawk's Game Boy core)
        local ok, list = pcall(memory.getmemorydomainlist)
        local names = {}
        if ok and type(list) == "table" then for _, d in pairs(list) do names[d] = true end
        elseif ok and type(list) == "string" then for d in list:gmatch("[^\r\n]+") do names[d] = true end end
        for _, d in ipairs({"CartRAM", "Cart RAM", "SRAM", "SaveRAM"}) do
            if names[d] then M.sramDomain = d; break end
        end
        if M.sramDomain then
            M.readSram = function(off) return memory.readbyte(off, M.sramDomain) end
        end
    end
end

-- Shiny by DVs: Defense, Speed and Special 10, Attack 2/3/6/7/10/11/14/15.
function M.shiny(dvAtkDef, dvSpdSpc)
    local atk, def, spd, spc = dvAtkDef >> 4, dvAtkDef & 15, dvSpdSpc >> 4, dvSpdSpc & 15
    return def == 10 and spd == 10 and spc == 10 and (atk & 2) == 2
end

-- One mon from 32 bytes read by rd(i), i = 0..31.
-- The testing switch: every Pokemon counts as shiny (team, goals) - so the
-- whole run can be tested without waiting for shinies. Never on the stream.
M.ALL_SHINY = false

local function mon_from(rd)
    local m = {species = rd(0), item = rd(1), moves = {}, pp = {},
        otId = rd(6) * 256 + rd(7), exp = rd(8) * 65536 + rd(9) * 256 + rd(10),
        dvs = {rd(21), rd(22)}, happiness = rd(27), level = rd(31)}
    -- (Gen 2 has no ID number for a Pokemon - the closest thing is
    -- everything else that can differ: stat EXP and Crystal's caught data
    -- (time, level, place) too - data/pc.lua's ident, for twins: two shinies
    -- of a species share all DVs 1 time in 8)
    local se = {}
    for i = 11, 20 do se[#se + 1] = string.format("%02X", rd(i)) end
    m.statExp = table.concat(se)
    m.caught = rd(29) * 256 + rd(30)
    for i = 0, 3 do
        local mv = rd(2 + i)
        if mv ~= 0 then m.moves[#m.moves + 1] = mv; m.pp[#m.pp + 1] = rd(23 + i) & 0x3F end
    end
    m.shiny = M.shiny(m.dvs[1], m.dvs[2])
    -- (who it is, wherever it sits: species, DVs, trainer ID - as data/pc.lua's fingerprint)
    m.fp = require("data.family").fp(m.species, m.dvs[1], m.dvs[2], m.otId)   -- (the same after evolving)
    if M.ALL_SHINY then m.realShiny, m.shiny = m.shiny, true end   -- (the testing switch)
    return m
end

local function name_from(rd, base)
    local t = {}
    for i = 0, 10 do
        local b = rd(base + i)
        if b == 0x50 then break end
        t[#t + 1] = charmap[b] or "?"
    end
    return table.concat(t)
end

local function valid_species(sp) return sp ~= nil and sp >= 1 and sp <= 251 end

-- The party for the overlay's team card: {{species, level, nick, shiny}, ...}
-- - really shiny, by the DVs. One read of the whole block: byte by byte is
-- ~300 calls into BizHawk, too many for a frame on the stream (2026-12-22).
-- nil: it doesn't read like a party (the title screen, a new game).
function M.party_brief()
    local rd
    local bulk = memory and memory.read_bytes_as_binary_string
    if bulk and not State.gs_where then
        local ok, s = pcall(bulk, A.partyCount - 0xC000, A.partyNicknames + 66 - A.partyCount, "WRAM")
        if ok and type(s) == "string" then rd = function(a) return s:byte(a - A.partyCount + 1) or 0 end end
    end
    rd = rd or State.read8
    local n = rd(A.partyCount)
    if n < 1 or n > 6 then return nil end
    local out = {}
    for i = 1, n do
        local base = A.party + (i - 1) * A.partyLen
        local species, level, d1, d2 = rd(base), rd(base + 31), rd(base + 21), rd(base + 22)
        if not valid_species(species) or level < 1 or level > 100 then return nil end
        if rd(A.partySpecies + i - 1) ~= EGG then
            out[#out + 1] = {species = species, level = level, nick = name_from(rd, A.partyNicknames + (i - 1) * 11),
                shiny = d2 == 0xAA and d1 % 16 == 10 and (d1 // 16) % 4 >= 2}
        end
    end
    return out
end

-- The party: {{key = "party:1", slot = 1, species, level, moves, shiny,
-- hp, maxhp, status, egg, nickname, ...}, ...}
function M.party()
    local r = State.read8
    local out = {}
    local n = r(A.partyCount)
    if n > 6 then return out end
    for i = 1, n do
        local base = A.party + (i - 1) * A.partyLen
        local m = mon_from(function(k) return r(base + k) end)
        m.egg = r(A.partySpecies + i - 1) == EGG
        m.status = r(base + 32)
        m.hp = r(base + 34) * 256 + r(base + 35)
        m.maxhp = r(base + 36) * 256 + r(base + 37)
        m.nickname = name_from(r, A.partyNicknames + (i - 1) * 11)
        m.key, m.where, m.slot = "party:" .. i, "party", i
        if valid_species(m.species) then out[#out + 1] = m end
    end
    return out
end

-- Box n (1-14): its mons, or nil and why if it doesn't read right (a new
-- game's boxes before the first save can hold anything).
M.BOX_BYTES = 1 + MONS_PER_BOX + 1 + MONS_PER_BOX * BOXMON + 2 * MONS_PER_BOX * 11
-- (a box unchanged since its last read - BizHawk's hash of its bytes, one
-- cheap call - comes from the last read: the 14 boxes' full reads every
-- 10-20 s of the hunt's planning stood the player still on the stream,
-- 2026-12-19. Copies, so a caller's changes never reach the kept one.)
local boxKept = {}
local function copy_mon(m)
    -- Box records have just three mutable arrays. Keep copies private
    -- without walking every field with pairs on every cache hit.
    return {species=m.species, item=m.item, otId=m.otId, exp=m.exp,
        moves={table.unpack(m.moves)}, pp={table.unpack(m.pp)}, dvs={m.dvs[1], m.dvs[2]},
        happiness=m.happiness, level=m.level, statExp=m.statExp, caught=m.caught,
        shiny=m.shiny, realShiny=m.realShiny, fp=m.fp, egg=m.egg, nickname=m.nickname,
        key=m.key, where=m.where, box=m.box, slot=m.slot}
end
local box_read
function M.box(n)
    Budget.check()
    local cur = State.read8(A.curBox) + 1
    local off = (n == cur) and (State.gs_where and CUR_BOX_GS or CUR_BOX) or box_offset(n)
    local hash
    if M.sramDomain and memory and memory.hash_region ~= nil then
        local okH, h = pcall(memory.hash_region, off, M.BOX_BYTES, M.sramDomain)
        if okH and type(h) == "string" then hash = h .. "|" .. off end
    end
    local kept = boxKept[n]
    if hash and kept and kept.hash == hash then
        local out = {}
        for i, m in ipairs(kept.list) do out[i] = copy_mon(m) end
        return out
    end
    local list, why, raw = box_read(n, off, kept)
    if hash and list then
        local k = {}
        for i, m in ipairs(list) do k[i] = copy_mon(m) end
        boxKept[n] = {hash = hash, list = k, raw = raw}
    else
        boxKept[n] = nil
    end
    return list, why
end
box_read = function(n, off, kept)
    local rs, raw = M.readSram
    if M.sramDomain and memory and memory.read_bytes_as_binary_string then
        local ok, bytes = pcall(memory.read_bytes_as_binary_string, off, M.BOX_BYTES, M.sramDomain)
        if ok and type(bytes) == "string" and #bytes == M.BOX_BYTES then
            raw = bytes
            rs = function(o) return bytes:byte(o - off + 1) end
        end
    end
    -- (the whole box in one read when BizHawk can - each memory.readbyte is a
    -- call into the emulator, ~1,100 a box: team picks read all 14, 2026-11-20)
    if not raw and M.sramDomain and memory and memory.read_bytes_as_array ~= nil then
        local okB, bytes = pcall(memory.read_bytes_as_array, off, M.BOX_BYTES, M.sramDomain)
        if okB and type(bytes) == "table" then
            local base = bytes[0] ~= nil and 0 or 1      -- (0- or 1-based, either way)
            local plain = M.readSram
            rs = function(o)
                local v = bytes[o - off + base]
                if v == nil then return plain(o) end
                return v
            end
        end
    end
    local count = rs(off)
    if count > MONS_PER_BOX then return nil, "count " .. count end
    if count > 0 and rs(off + 1 + count) ~= 0xFF then return nil, "species list not ended" end
    local out = {}
    for i = 1, count do
        Budget.check()
        local sp = rs(off + i)
        local base = off + 1 + MONS_PER_BOX + 1 + (i - 1) * BOXMON
        local nick = off + 1 + MONS_PER_BOX + 1 + MONS_PER_BOX * BOXMON + MONS_PER_BOX * 11 + (i - 1) * 11
        -- A catch usually appends one slot. Compare every byte we decode
        -- so a rename, move change or PC swap still invalidates that slot.
        local old = kept and kept.raw
        local function same(at, len)
            return raw:sub(at - off + 1, at - off + len) == old:sub(at - off + 1, at - off + len)
        end
        local prior = old and kept.list[i]
        if raw and prior and prior.slot == i and old:byte(i + 1) == sp
            and same(base, BOXMON) and same(nick, 11) then
            out[#out + 1] = copy_mon(prior)
            goto next_slot
        end
        local m = mon_from(function(k) return rs(base + k) end)
        if sp ~= m.species and sp ~= EGG then return nil, "species list doesn't match slot " .. i end
        m.egg = sp == EGG
        m.nickname = name_from(rs, nick)
        m.key, m.where, m.box, m.slot = "box:" .. n .. ":" .. i, "box", n, i
        if valid_species(m.species) then out[#out + 1] = m end
        ::next_slot::
    end
    return out, nil, raw
end

-- Only the active box can change on a catch. Match the cache in M.box.
function M.battle_stamp()
    if State.gs_where then return true end
    if not (memory and memory.hash_region and M.sramDomain) then return nil end
    local hash = memory.hash_region(CUR_BOX, M.BOX_BYTES, M.sramDomain)
    if type(hash) == "string" then return M.current_box() .. "|" .. hash end
end

function M.current_box() return State.read8(A.curBox) + 1 end
-- The current box's count as the game keeps it (sBoxCount - what it checks
-- before it takes a ball), nil when it doesn't read right.
function M.box_count()
    local ok, c = pcall(M.readSram, State.gs_where and CUR_BOX_GS or CUR_BOX)
    if not ok or type(c) ~= "number" or c > MONS_PER_BOX then return nil end
    return c
end
-- Only these two counts can grow during a wild battle. Avoid decoding
-- fourteen boxes in the catch callback.
function M.catch_counts()
    local party, box = State.read8(A.partyCount), M.box_count()
    if party <= 6 and box then return party + box, party == 6 and box == 20 end
end

function M.player_id() return State.read8(A.playerId) * 256 + State.read8(A.playerId + 1) end

-- Everything owned (party, then boxes 1-14), and a list of boxes that
-- didn't read right.
function M.all()
    local out, bad = {}, {}
    for _, m in ipairs(M.party()) do out[#out + 1] = m end
    for n = 1, 14 do
        local list, why = M.box(n)
        if list then for _, m in ipairs(list) do out[#out + 1] = m end
        else bad[#bad + 1] = n .. " (" .. why .. ")" end
    end
    Budget.check()      -- (what's done with them next starts with a look at the clock)
    return out, bad
end

-- For data/team.lua: the owned mons (no eggs), with the starter marked -
-- the first of the starter's line (starterLine = {species ids}) with the
-- player's own trainer ID.
function M.for_team(starterLine)
    local all = M.all()
    local line = {}
    for _, sp in ipairs(starterLine or {}) do line[sp] = true end
    local me = M.player_id()
    local out, starterSet = {}, false
    for _, m in ipairs(all) do
        if not m.egg then
            if not starterSet and line[m.species] and m.otId == me then m.starter = true; starterSet = true end
            out[#out + 1] = m
        end
    end
    return out
end

return M
