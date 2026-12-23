-- The encounter panel's one-off row: only while a soft-reset loop runs, the
-- one it's after, with its resets (data/soft_reset.lua -> data/overlay_feed.lua).
package.path = "bot/modules/?.lua;" .. package.path
local function source(name)
    local f = assert(io.open("bot/modules/data/" .. name, "rb")); local s = f:read("a"):gsub("\r\n", "\n"); f:close(); return s
end
-- The feed's part, as it is in the file.
local feedSrc = source("overlay_feed.lua")
local part = assert(feedSrc:match("(M%.hunting = nil\nlocal function statics_here.-\nend)\n"))
local feed, statics = load("local M = {targetList = {16}}\nfunction M.set_targets(l) M.targetList = l end\n" .. part .. "\nreturn M, statics_here")()
assert(statics() == nil, "a row without a hunt")
-- The loops' wrapper, round stand-ins for the loops.
OverlayFeed = feed
local srSrc = source("soft_reset.lua")
local wrap = assert(srSrc:match('(for _, name in ipairs%({"gift_until_shiny", "static_until_shiny"}%).-\nend)\n'))
local seen
local M = {
    static_until_shiny = function(spec, opts)
        seen = statics()
        OverlayFeed.hunting.resets = 1204
        assert(statics()[1].resets == 1204 and AutocrystalSoftResetting)
        return true, {resets = 1204}
    end,
    gift_until_shiny = function() assert(statics()[1].species == 175 and statics()[1].resets == 0); error("boom", 0) end,
}
load("local M = ...\n" .. wrap)(M)
local ok, info = M.static_until_shiny({species = 185}, {start = 7})
assert(ok and info.resets == 1204 and seen[1].species == 185 and seen[1].resets == 7)
assert(statics() == nil and feed.targetList[1] == 16, "still listed after the hunt")
assert(not pcall(M.gift_until_shiny, {species = 175}))
assert(statics() == nil and AutocrystalSoftResetting == nil, "still listed after an error")
-- (a random egg: no species known, no row)
M.gift_until_shiny = nil
-- Both loops keep the count.
local _, n = srSrc:gsub("n = n %+ 1\n.-M%.hunting%.resets = n end\n", "")
assert(n == 2, n)
print("hunting_row_test passed")
