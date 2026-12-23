-- Run from the repository root with Lua 5.4.
package.path = "bot/modules/?.lua;" .. package.path
local World = require("data.world")
World.load(require("data.world_data"))
local now, epoch = 0, "a"
os.time = function() return now end
memory = {hash_region = function() return epoch end}
local joey = {map=World.key_of("Route30"), x=3, y=28, face="Left"}
local grass = {map=World.key_of("Route46"), x=7, y=25, face="Right"}
local talk = {map=joey.map, tiles=World.talk_spots(joey.map, 2, 28)}
local function trip()
    World._stats = {exp=0, costN=0, costT=0}
    local opts = {flag=function() return false end, trainers=true, block={}}
    local out = assert(World.route(grass, talk, opts))
    local back = assert(World.route(joey, {map=grass.map, x=grass.x, y=grass.y}, opts))
    assert(#out > 80 and #back > 80)
    print(#out, #back, World._stats.exp)
    return World._stats.exp
end
assert(trip() > 0)
now = 1801
assert(trip() == 0, "rematch replanned")
epoch = "b"
assert(trip() > 0, "ignored changed event flags")
