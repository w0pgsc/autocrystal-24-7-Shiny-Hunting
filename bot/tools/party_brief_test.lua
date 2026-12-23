-- The overlay's team card (Collection.party_brief): a real party block, read
-- from the stream's autosave of 2026-12-22 (wPartyCount .. nicknames).
package.path = "bot/modules/?.lua;" .. package.path
local HEX = "040c295c9fffffff0c00214f4e5ddc0e00164614831ab4135b1e6f11d1aaaa230f1e19ff00840411000000320032001a001c00230026002629008d300000dc0e0002f4033f02e1029503b2030899b50f140000ff00c22c090000001d001d000f000d0011000b000d5c005f7ab4d4dc0e00071205af078f04ff099f0599de42141e0a05ff00c5050e00000023002300130012001e002200109f530a2b6337dc0e001541126d158d105c1af510e7faaa231e1418ff00c501130000003b003b002c00290022002200234a0021000000dc0e00000900000000000000000000aaaa230000004700422c020000000d000d000800090006000600064a0021000000dc0e00000900000000000000000000aaaa230000004700422c020000000d000d0008000900060006000680505050505050500000008050505050505050000000805050505050505000000080505050505050500000008050505050505050000000805050505050505000000081949393849185918484509994818093505050505050868092938b98505050505082918e828e8d809650505086848e839483845050505086848e8394838450505050"
local block = HEX:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end)
local calls = 0
memory = {read_bytes_as_binary_string = function(off, len, domain)
    calls = calls + 1
    assert(domain == "WRAM" and off == 0x1CD7 and len == #block, off .. " " .. len)
    return block
end}
local C = require("data.collection")
C.setup({read8 = function() error("read byte by byte") end}, dofile("bot/modules/data/battle_data.lua").charmap)
local p = C.party_brief()
assert(calls == 1 and #p == 4)
local want = {{12, 17, "BUTTERFREE", true}, {41, 9, "ZUBAT", false}, {92, 14, "GASTLY", false}, {159, 19, "CROCONAW", true}}
for i, w in ipairs(want) do
    local m = p[i]
    assert(m.species == w[1] and m.level == w[2] and m.nick == w[3] and m.shiny == w[4],
        i .. ": " .. tostring(m.species) .. " " .. tostring(m.level) .. " " .. tostring(m.nick) .. " " .. tostring(m.shiny))
end
-- An egg is left out; a block that is no party gives nothing.
local real = block
block = real:sub(1, 2) .. "\xFD" .. real:sub(4)
assert(#C.party_brief() == 3)
block = ("\0"):rep(#real)
assert(C.party_brief() == nil)
block = "\6" .. ("\255"):rep(#real - 1)
assert(C.party_brief() == nil)
print("party_brief_test passed")
