-- Run from the repository root. Optional first argument is a baseline screen.lua.
package.path = "bot/modules/?.lua;" .. package.path
local frame, scalar, bulk = 0, 0, 0
local data = {}
for i = 1, 360 do data[i] = 0 end
emu = {framecount = function() return frame end}
memory = {
    getmemorydomainlist = function() return {"WRAM"} end,
    readbyte = function(a)
        scalar = scalar + 1
        return data[a - 0x4A0 + 1]
    end,
    read_bytes_as_array = function(a, n, domain)
        assert(a == 0x4A0 and n == 360 and domain == "WRAM")
        bulk = bulk + 1
        return data
    end,
}
local State = require("data.game_state")
local Screen = arg[1] and dofile(arg[1]) or require("data.screen")
Screen.setup(State, nil, {[1]="A"})
local start = os.clock()
for i = 1, 6000 do
    frame = i
    assert(Screen.text() == "" and not Screen.cursor())
end
print(("text + cursor: %g scalar, %g bulk, %.3f ms/frame"):format(
    scalar / frame, bulk / frame, (os.clock() - start) * 1000 / frame))
if arg[1] then return end
assert(scalar == 0 and bulk == frame)
Screen.yes_no()
Screen.text()
assert(bulk == frame)
frame = frame + 1
data[1], data[2] = Screen.CURSOR, 1
assert(Screen.cursor().word == "A" and Screen.text() == "A")
assert(bulk == frame)
memory.read_bytes_as_array = nil
frame = 1
assert(Screen.cursor().word == "A" and Screen.text() == "A" and scalar == 360)
frame, data[1] = 2, 0
assert(not Screen.cursor() and scalar == 720)
