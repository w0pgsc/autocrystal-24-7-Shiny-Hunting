package.path = "bot/modules/?.lua;" .. package.path
local P = require("data.profiler")
local frames, polls, lines = 0, 0, {}
emu = {frameadvance = function() frames = frames + 1 end}
client = {get_approx_framerate = function()
    polls = polls + 1
    return polls >= 2 and 47.5 or 60
end}
local now = 100
os.time = function() return now end
io.open = function(path, mode)
    assert(path == "profile.txt" and (mode == "a" or mode == "w"))
    return {seek=function() return 199999 end, write=function(_, s) lines[#lines + 1] = s end, close=function() end}
end
local hook = debug.gethook()
P.watch("profile.txt")
P.watch("profile.txt")
for _ = 1, 180 do emu.frameadvance() end
assert(debug.gethook() == hook and frames == 180 and polls == 3)
assert(#lines == 1 and lines[1]:find("!! real frame rate 47.5", 1, true))
now = 110
for _ = 1, 60 do emu.frameadvance() end
assert(#lines == 2 and lines[2]:find("2 low samples"))
