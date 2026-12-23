-- The chat's name for a shiny that came without a battle (data/nickname.lua's
-- asked_shiny / answer_question): the starter, gifts, prizes, the contest's, eggs.
package.path = "bot/modules/?.lua;" .. package.path
local RAM = {}
local oldMemory, oldNames, oldFeed = memory, PokemonNames, OverlayFeed
memory = {readbyte = function(a) return RAM[a] or 0 end}
PokemonNames = {[29] = "Nidoran-F", [122] = "Mr. Mime", [123] = "Scyther", [158] = "Totodile", [175] = "Togepi"}
local rows = {}
OverlayFeed = {note_nickname = function(sp, name, by) rows[#rows + 1] = sp .. name .. by end}
local function party(slot, species, d1, d2, n, list)
    for k in pairs(RAM) do RAM[k] = nil end
    RAM[0xD109], RAM[0xDCD7] = slot, n or slot + 1
    RAM[0xDCD8 + slot] = list or species
    local b = 0xDCDF + slot * 0x30
    RAM[b], RAM[b + 21], RAM[b + 22] = species, d1, d2
end
local Nick = require("data.nickname")
local GIFT = "Give a nickname to / the %s you / received?"
Nick.ENABLED = true
local function asked(name) return Nick.asked_shiny(GIFT:format(name)) end

party(0, 158, 0xFA, 0xAA); assert(asked("TOTODILE") == 158)
assert(not asked("SCYTHER"))                                  -- (one sent to the box: an old number left there)
assert(not Nick.asked_shiny("Do you want to take TOTODILE?")) -- (not the name question)
assert(Nick.asked_shiny("Give a nickname to / TOTODILE?") == 158)
party(0, 158, 0xFA, 0xAB); assert(not asked("TOTODILE"))      -- (Special 11)
party(0, 158, 0xDA, 0xAA); assert(not asked("TOTODILE"))      -- (Attack 13)
party(0, 158, 0xFB, 0xAA); assert(not asked("TOTODILE"))      -- (Defense 11)
party(5, 123, 0x2A, 0xAA); assert(asked("SCYTHER") == 123)
party(5, 123, 0x2A, 0xAA, 5); assert(not asked("SCYTHER"))    -- (past the party's end)
party(1, 29, 0x2A, 0xAA); assert(asked("NIDORAN♀") == 29)
party(1, 122, 0x3A, 0xAA); assert(asked("MR.MIME") == 122)
party(2, 175, 0xAA, 0xAA, 3, 0xFD); assert(not Nick.asked_shiny("Give a nickname to / TOGEPI?"))   -- (an egg still)
party(2, 175, 0xAA, 0xAA); assert(Nick.asked_shiny("Give a nickname to / TOGEPI?") == 175)

local answered, used, said = 0, 0, {}
package.loaded["data.screen"] = {answer = function(yes) assert(yes == true); answered = answered + 1 end}
local typed = true
Nick.next_name = function() return Nick.waiting end
Nick.type_name = function() if typed then return true end return false, "test" end
Nick.credit = function(name, shown) return shown .. " is now " .. name, "Viewer", 3 end
Nick.used = function() used = used + 1 end
local function ask() return Nick.answer_question("Give a nickname to / TOGEPI?", nil, nil, function(t) said[#said + 1] = t end) end
assert(ask() == false and answered == 0)                      -- (no name waiting: NO as before)
Nick.waiting = "Ash"
assert(ask() and answered == 1 and used == 1 and Nick.last.name == "Ash" and Nick.last.species == 175)
assert(rows[1] == "175AshViewer" and said[1] == "Togepi is now Ash")
Nick.no_row = true
assert(ask() and #rows == 1)                                  -- (a reset loop's gift: its row comes later)
Nick.no_row, Nick.last, typed = nil, nil, false
assert(ask() and used == 2 and Nick.last == nil)              -- (typing failed: the name waits)
Nick.ENABLED = false
assert(ask() == false)
for _, m in ipairs({"data.nickname", "data.screen"}) do package.loaded[m] = nil end
memory, PokemonNames, OverlayFeed = oldMemory, oldNames, oldFeed
print("ok gift_name_test")
