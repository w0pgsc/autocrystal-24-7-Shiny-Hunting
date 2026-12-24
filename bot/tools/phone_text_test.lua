-- Run from the repository root with Lua 5.4.
local wait = dofile("bot/modules/data/button_wait.lua")
local frame, hooks, keys = 0, {}, {}
emu = {framecount = function() return frame end, frameadvance = function() frame = frame + 1 end}
joypad = {set = function(k) keys[#keys + 1] = next(k) end}
local rom = {
    [0x0AD9] = "cdf50acd570af0a7e603", [0x0A8D] = "e52106c6cd060be1cd57",
    [0x0AA5] = "cd570af0a9e60328f7c9", [0x0A36] = "cd5a04cd8409f0a7e603",
    [0x90241] = "48000e246f420248d054",
    [0x3162] = "eab2cfcd8409fad7c2",
}
memory = {read_bytes_as_binary_string = function(addr)
    return (rom[addr] or ""):gsub("..", function(h) return string.char(tonumber(h, 16)) end)
end}
assert(wait.setup(0x54, 0))
wait.register({RegisterROMHook = function(addr, fn) hooks[addr] = fn end})
local menu, choice = false, false
local screen = {menu_waiting = function() return menu end, yes_no = function() return choice end,
    yes_no_waiting = function() return menu and choice ~= nil end}
local function step(addr)
    hooks[addr]()
    return wait.advance_text(screen)
end
assert(step(0x3162) and step(0x3162) and step(0x0AD9))
assert(table.concat(keys) == "BBA" and not wait.waiting())
menu = true
assert(not step(0x3162) and not step(0x0AD9) and wait.waiting())
menu, choice = false, true
assert(not step(0x3162) and not step(0x0AD9) and wait.waiting())
choice = false
hooks[0x0AD9]()
frame = frame + 1
assert(not wait.advance_text(screen) and wait.waiting())
-- Exercise the hunt interruption path without a specific phone stack.
local Walker = dofile("bot/modules/data/walker.lua")
local first = frame
local state = {in_battle=function() return false end,
    script_running=function() return frame < first + 3 end}
Walker.setup({}, state, wait, {RegisterROMHook=function() end})
Walker.screen = screen
emu.frameadvance = function()
    frame = frame + 1
    if frame == first + 1 then hooks[0x3162]() end
    if frame == first + 2 then hooks[0x0AD9]() end
end
hooks[0x3162]()
assert(not Walker.interruptions({}))
assert(table.concat(keys) == "BBABBA")
-- A hook before the emulator increments its counter, consumed once.
emu.frameadvance = function() frame = frame + 1 end
for _, addr in ipairs({0x3162, 0x0AD9}) do
    hooks[addr]()
    frame = frame + 1
    assert(wait.advance_text(screen, true))
    assert(not wait.advance_text(screen, true))
end
assert(table.concat(keys) == "BBABBABA")
-- A prompt that ends the call. Count any extra held/release frames
-- after the game took the first input.
hooks[0x0AD9]()
frame = frame + 1
first = frame
state.script_running = function() return frame == first end
assert(not Walker.interruptions({}))
print("delayed phone arrow", frame - first, "frames")
assert(frame - first == 1)
-- The ringing script changes banks for the caller's text.
first = frame
state.script_running = function() return frame < first + 6 end
state.read8 = function(addr)
    if frame == first then return ({[0xD439]=0x24,[0xD43A]=0x47,[0xD43B]=0x42})[addr] end
    return 0
end
assert(not Walker.interruptions({}))
assert(frame == first + 6 and table.concat(keys):sub(-6) == "BABABA")
print("phone text OK")
