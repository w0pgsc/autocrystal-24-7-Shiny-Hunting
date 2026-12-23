-- nickname.lua (lives in modules/data/)
-- The stream names the next shiny. Chat draws (data/name_draw.lua) or a
-- name waiting in play_next_nickname.txt, and the next SHINY caught gets it.
-- Every other catch keeps the old answer to "Give a nickname?": NO.
-- Every way a shiny comes, not only wild ones: the fighter asks for_catch in a battle,
-- the script runners (story.lua, contest.lua, game_corner.lua) ask
-- M.answer_question - the starter, gifts, prizes, the contest, a hatched egg.
--
-- The naming screen is driven with real buttons only (no name written into
-- memory - the run stays vanilla): the cursor's column and row are read
-- back after each press (its sprite struct: VAR1 = column 0-8, VAR2 = row
-- 0-4), SELECT flips the letter case, A types, START puts the cursor on
-- END. Anything going wrong: every letter deleted (B) and END - the game
-- then keeps the species' own name, never a half-typed one.
--
-- The game's letters (data/text/name_input_chars.asm, a Pokemon's name: 10
-- at most): A-Z a-z, the space, - ? ! / . , and ( ) : ; [ ]. Anything else
-- is dropped by M.clean.

local M = {}

local script_dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
M.FILE = NICKNAME_FILE or (script_dir .. "play_next_nickname.txt")
M.USED_FILE = NICKNAME_USED_FILE or (script_dir .. "play_nicknames.txt")
M.MAX = 10
-- Off unless the launcher's "streamNames" setting is on (play.lua sets it).
M.ENABLED = false

local A = {
    curLen = 0xC6D2,        -- wNamingScreenCurNameLength
    maxLen = 0xC6D3,        -- wNamingScreenMaxNameLength
    cursor = 0xC6D5,        -- wNamingScreenCursorObjectPointer (dw)
    case = 0xCF64,          -- wNamingScreenLetterCase (0 upper, 1 lower)
    emon = 0xD206,          -- wEnemyMon (DVs at +6, +7)
    tempWild = 0xD22E,      -- wTempWildMonSpecies (a transformed Ditto's species differs)
    curMon = 0xD109,        -- wCurPartyMon: the one just given (GivePoke) or hatched
    partyCount = 0xDCD7, partySpecies = 0xDCD8, party = 0xDCDF, partyLen = 0x30,
}

-- Where each letter sits: {case, column, row} (case 0: the page the
-- screen opens on, capitals; 1: lower case). The space is on both pages.
local GRID = {}
do
    local pages = {
        [0] = {"ABCDEFGHI", "JKLMNOPQR", "STUVWXYZ ", "-?!/.,   "},
        [1] = {"abcdefghi", "jklmnopqr", "stuvwxyz ", "x():;[]  "},
    }
    for case, rows in pairs(pages) do
        for row, s in ipairs(rows) do
            for col = 1, #s do
                local c = s:sub(col, col)
                -- (the lower page's first symbol is the game's multiply
                -- sign, not an x - left out; the blanks at the ends of the
                -- symbol rows aren't letters)
                if not (case == 1 and row == 4 and col == 1) and not (row == 4 and c == " ") then
                    if not GRID[c] or c == " " then
                        GRID[c] = GRID[c] or {}
                        GRID[c][case] = {col - 1, row - 1}
                    end
                end
            end
        end
    end
end

-- Only the letters the game can type, no spaces at the ends.
local function typeable(name)
    if type(name) ~= "string" then return "" end
    local out = {}
    for c in name:gmatch(".") do if GRID[c] then out[#out + 1] = c end end
    return (table.concat(out):gsub("^%s+", ""):gsub("%s+$", ""))
end
-- A name the game can type, or nil: only its letters, at most 10.
function M.clean(name)
    local s = typeable(name):sub(1, M.MAX):gsub("%s+$", "")
    return s ~= "" and s or nil
end
function M.too_long(name) return #typeable(name) > M.MAX end

-- A waiting draw wins over a later manual edit. Keep the manual name for
-- the following shiny. Manual names are used when the pool is empty.
function M.winner_file() return M.FILE .. ".winner" end

local function read_name(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local line = f:read("l")
    f:close()
    return M.clean(line)
end

function M.pending()
    return read_name(M.winner_file()) or read_name(M.FILE)
end

-- Used: gone from the waiting file, kept in the list of names given.
function M.used(name, species)
    os.remove(read_name(M.winner_file()) and M.winner_file() or M.FILE)
    local f = io.open(M.USED_FILE, "a")
    if f then f:write(string.format("%s\t%s\t%s\n", os.date("%Y-%m-%d %H:%M"), tostring(species), name)); f:close() end
end

local function raw8(a) return memory.readbyte(a, "System Bus") end
-- A Crystal address (A below): on Gold/Silver, the same variable there
-- (data/game_state.lua's M.gs_where). A pointer read out of RAM is raw8's.
local function r8(a)
    local G = package.loaded["data.game_state"]
    if G and G.gs_where then a = G.gs_where(a); if a == nil then return 0 end end
    return raw8(a)
end

-- Is the Pokemon just caught a real shiny (not a Ditto that turned into one)?
function M.caught_shiny()
    local species = r8(A.emon)
    if species == 0 or species ~= r8(A.tempWild) then return false, species end
    local d1, d2 = r8(A.emon + 6), r8(A.emon + 7)
    local atk, def, spd, spc = d1 // 16, d1 % 16, d2 // 16, d2 % 16
    local shiny = def == 10 and spd == 10 and spc == 10 and (atk & 2) == 2
    return shiny, species
end

-- The name for this catch (asked at "Give a nickname?"), or nil: NO.
function M.for_catch()
    if not M.ENABLED then return nil end
    if not M.caught_shiny() then return nil end
    return M.next_name()
end

-- Who names the next one: the waiting winner, else a draw from the pool,
-- else the manual name; nil: nobody.
function M.next_name()
    local name = read_name(M.winner_file()) or nil
    if name then return name end
    local ok, draw = pcall(require, "data.name_draw")
    if not ok then print("Could not prepare nickname draw: " .. tostring(draw)); return end
    if draw.count() == 0 then return read_name(M.FILE) end
    local winner = draw.draw(nil, function(e, count)
        -- Keep attribution across retries and restarts. Manual files have one line.
        local path = M.winner_file()
        local tmp = path .. ".tmp"
        local f = io.open(tmp, "w")
        if not f then os.remove(tmp); return false end
        local wrote = f:write(e.name, "\ndraw\t", count, "\t", e.display, "\n")
        if f:close() and wrote then
            os.remove(path)
            if os.rename(tmp, path) then return true end
        end
        os.remove(tmp)
        return false
    end)
    return winner and winner.name
end

function M.credit(name, species)
    local f = io.open(M.winner_file(), "r") or io.open(M.FILE, "r")
    if not f then return end
    local first, meta = f:read("l", "l")
    f:close()
    local count, display = (meta or ""):match("^draw\t(%d+)\t(.+)$")
    if first ~= name or not count then return end
    display = require("data.name_draw").safe_display(display)
    return ("%s is now %s - named by %s (1 of %s entries)"):format(species, name, display, count), display, count
end

local cursor_pos
local function names() return PokemonNames or require("data.pokemon_names") end

-- "Give a nickname to the X you received?" / "Give a nickname to X?" out of a
-- battle: is the one it asks about a shiny? Its species, or nil. (By
-- wCurPartyMon, and only when the question names that very species - one sent
-- to the box leaves an old number there.)
function M.asked_shiny(text)
    local t = tostring(text):lower():gsub(" / ", " ")
    if not (t:find("nickname", 1, true) or t:find("you received?", 1, true)) then return nil end
    local i, n = r8(A.curMon), r8(A.partyCount)
    if n < 1 or n > 6 or i >= n then return nil end
    local base = A.party + i * A.partyLen
    local species = r8(base)
    local name = names()[species]
    if not name or r8(A.partySpecies + i) ~= species then return nil end
    -- (letters only: the screen's own signs - NIDORAN's, MR.MIME's - read differently)
    local function plain(s) return (s:lower():gsub("[^%a]", "")) end
    if not plain(t):find(plain((name:gsub("%-[FM]$", ""))), 1, true) then return nil end
    local d1, d2 = r8(base + 21), r8(base + 22)
    if d1 % 16 ~= 10 or d2 ~= 0xAA or (d1 // 16) & 2 ~= 2 then return nil end
    return species
end

-- The YES/NO that's waiting asks for a shiny's nickname and there's a name:
-- answered YES, typed in, said. True when it was dealt with (the name taken
-- or not); false: not ours - the caller answers as before. M.last: what was
-- named - {species, name, namer, entries, at}.
function M.answer_question(text, press, frames, say)
    if not M.ENABLED then return false end
    local species = M.asked_shiny(text)
    local name = species and M.next_name()
    if not name then return false end
    require("data.screen").answer(true, press)
    local shown = names()[species]
    local ok, typed, why = pcall(M.type_name, name, press, frames, say)
    if ok and typed then
        local credit, display, entries = M.credit(name, shown)
        M.used(name, species)
        M.last = {species = species, name = name, namer = display or "", entries = entries, at = os.time()}
        say(credit or string.format("The shiny %s is named %s - the stream's pick.", shown, name))
        -- (its row on the overlay, when it's there already: an egg that
        -- hatched, the contest's; a reset loop's gift comes with its result -
        -- until then the top row could be an older one of the same species)
        if not M.no_row and OverlayFeed and OverlayFeed.note_nickname then pcall(OverlayFeed.note_nickname, species, name, display or "") end
    else
        say(string.format("Couldn't type the name %s (%s) - the shiny keeps its own name; the name waits for the next one.",
            name, tostring(ok and why or typed)))
    end
    return true
end

function cursor_pos()
    local p = r8(A.cursor) + r8(A.cursor + 1) * 256
    if p < 0xC000 or p > 0xDFFF then return nil end
    return raw8(p + 0x0C), raw8(p + 0x0D)       -- column, row
end

-- On the naming screen? Its bottom row on screen ("lower/UPPER DEL END" -
-- the RAM values stay behind after it closes), a Pokemon's name length,
-- the cursor set up.
function M.on_screen()
    local t = require("data.screen").text()
    return t:find("DEL", 1, true) ~= nil and t:find("END", 1, true) ~= nil
        and r8(A.maxLen) == M.MAX and cursor_pos() ~= nil
end

-- Types name on the naming screen and confirms it. press(btn, hold) and
-- frames(n) are the caller's (the fighter's). Returns true when the game
-- took the whole name.
function M.type_name(name, press, frames, say)
    say = say or function() end
    -- the screen up and taking input
    local up = false
    for _ = 1, 240 do
        if M.on_screen() and r8(A.curLen) == 0 then up = true; break end
        emu.frameadvance()
    end
    if not up then return false, "no naming screen" end
    frames(20)
    local function move_to(col, row)
        for _ = 1, 40 do
            local c, rw = cursor_pos()
            if not c then return false end
            if c == col and rw == row then return true end
            local btn
            if rw ~= row then btn = rw < row and "Down" or "Up"
            else btn = c < col and "Right" or "Left" end
            press(btn, 2); frames(3)
        end
        return false
    end
    local ok, why = true, nil
    for i = 1, #name do
        local ch = name:sub(i, i)
        local spot = GRID[ch]
        local case = r8(A.case)
        if not spot[case] then
            press("Select", 2); frames(8)
            if r8(A.case) == case then press("Select", 2); frames(8) end
            case = r8(A.case)
        end
        local at = spot[case]
        if not at then ok, why = false, "letter case for " .. ch; break end
        if not move_to(at[1], at[2]) then ok, why = false, "cursor to " .. ch; break end
        local before = r8(A.curLen)
        for _ = 1, 3 do
            press("A", 2); frames(6)
            if r8(A.curLen) > before then break end
        end
        if r8(A.curLen) ~= before + 1 then ok, why = false, "typing " .. ch; break end
    end
    if not ok then
        -- every letter gone again: the species' own name, never half a name
        for _ = 1, 20 do
            if r8(A.curLen) == 0 then break end
            press("B", 2); frames(6)
        end
    end
    -- END: START puts the cursor there (a full name is put there by the game)
    press("Start", 2); frames(8)
    local c, rw = cursor_pos()
    if not (rw == 4 and c and c >= 6) then move_to(8, 4) end
    for _ = 1, 3 do
        press("A", 2)
        for _ = 1, 60 do
            if not M.on_screen() then break end
            emu.frameadvance()
        end
        if not M.on_screen() then break end
    end
    if M.on_screen() then return false, "stuck on the naming screen" end
    return ok, why
end

-- For tests.
M._GRID = GRID
M._cursor_pos = cursor_pos
return M
