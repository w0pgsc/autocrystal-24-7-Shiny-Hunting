-- Run from the repository root with Lua 5.4.
package.path = "bot/modules/?.lua;" .. package.path
local events = require("data.clip_events")
local evos = require("data.battle_data").evos
local stats = {is_already_caught = function(sp) return sp == 15 end}
local prior = {{species = 12, shiny = true}}
assert(events.first_family(10, evos, stats, {}, {}, {}))
assert(not events.first_family(13, evos, stats, {}, {}, {}))
assert(not events.first_family(10, evos, stats, prior, {}, {}))
assert(not events.first_family(10, evos, stats, {}, prior, {}))
assert(not events.first_family(10, evos, stats, {}, {}, prior))
prior[1].caught = false
assert(events.first_family(10, evos, stats, {}, prior, prior))
local active, now = true, 80
package.loaded["data.game_state"] = {in_battle = function() return active end}
local n = 0
emu = {framecount = function() return n end}
local clock = os.time
os.time = function() return now end
events.tick()
active, now = false, 98
events.tick()
now, n = 99, 1140
events.tick()
now, n = 100, 1200
events.tick()
active, n = true, 1215
events.tick()
local hook
local rom = "CD795A3013AFEACACF3E01E0E43E01EA89C6110101CD176E"
local header = "UE"
memory = {read_bytes_as_binary_string = function(addr, size, domain)
    assert(domain == "ROM")
    if addr == 0x141 then return header end
    if addr == 0x3FCAA then return (rom:gsub("..", function(h) return string.char(tonumber(h, 16)) end)) end
end}
local mem = {RegisterROMHook = function(addr, fn)
    assert(addr == 0x3FCBF)
    hook = fn
end}
events.register(mem)
assert(not hook)
header = "TE"
local valid = rom
rom = rom:sub(1, -3) .. "00"
events.register(mem)
assert(not hook)
rom = valid
events.register(mem)
now, n = 102, 1330
hook()
now, n = 110, 1815
hook()
local used = events.stamp()
n = 1830
events.ball(used)
events.ball(events.stamp())
now, n = 130, 3015
events.confirm()
active, now, n = false, 140, 3615
events.tick()
local path = os.tmpname()
if package.config:sub(1, 1) == "\\" and not path:match("^%a:") then
    path = assert(os.getenv("TEMP")) .. path .. "clip.txt"
else
    os.remove(path)
end
events.write(path, {"start=99", "end=142"}, "caught")
local fields = {}
for line in io.lines(path) do
    local key, value = line:match("^(%w[_%w]*)=([%d.]+)$")
    fields[key] = tonumber(value)
end
os.remove(path)
assert(fields.prev_battle_end == 98 and fields.battle_start == 100.25)
assert(fields.sparkle == 102 and fields.sparkle_frame == 1330)
assert(fields.first_ball == 110 and fields.caught == 130 and fields.battle_end == 140)
assert(fields.prev_battle_end_frame == 0 and fields.battle_start_frame == 1215)
assert(fields.first_ball_frame == 1815 and fields.caught_frame == 3015 and fields.battle_end_frame == 3615)
for _, outcome in ipairs({"fled", "fainted", "notneeded"}) do
    active, now = true, 150
    events.tick()
    active, now = false, 160
    events.tick()
    now = 165
    events.write(path, {}, outcome)
    local f = assert(io.open(path))
    local text = f:read("a")
    f:close()
    os.remove(path)
    assert(text:find("battle_end=160") and not text:find("caught="))
end
os.time = clock
package.loaded["data.clip_events"] = nil
package.preload["data.clip_events"] = function() error("missing") end
assert(require("data.fighter").fight)
assert(loadfile("bot/launcher.lua"))
print("Clip request passed")
