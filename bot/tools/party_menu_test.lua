-- Sample buttons every fourth frame, even when the menu hook already fired.
package.path = "bot/modules/?.lua;" .. package.path
local frame, row, phase, key = 0, 1, "closed"
local hooks, party = {}, {{fp="a"}, {fp="b"}}
local function no() return false end
package.loaded["data.collection"] = {party=function() return party end}
package.loaded["data.screen"] = {
    watch=function() return function() return 0 end end,
    menu_waiting=function() return phase ~= "menuClosed" end, cursor=function() end,
}
local pc = require("data.pc")
pc.fingerprint = function(m) return m.fp end
local ram = {[0xD03E]=1, [0xD03F]=1, [0xD1EA]=1, [0xD1EB]=16}
pc.setup({read8=function(a) return ram[a] or row end, script_running=no},
    {waiting=no}, {RegisterROMHook=function(_, fn, name) hooks[name] = fn end})
joypad = {set=function(k) key = next(k) end}
local prev, due
emu = {framecount=function() return frame end, frameadvance=function()
    frame = frame + 1
    assert(frame < 500)
    local button = frame % 4 == 0 and key ~= prev and key
    if not key or button then prev = key end
    key = nil
    if due == frame then phase = "startMenu"; hooks["PC startMenu"]() end
    if not button then return end
    if button == "Down" then row = row + 1; return end
    if button == "Up" then row = row - 1; return end
    if button == "Start" then
        assert(not due and frame >= 11)
        due = frame + 75
        return
    elseif button == "B" then phase = phase == "partyMenu" and "startMenu" or "menuClosed"
    elseif phase == "startMenu" then phase = "partyMenu"
    elseif phase == "partyMenu" then phase = "monSub"
    elseif phase == "monSub" then phase = "where"
    else
        assert(phase == "where" and row == 2)
        party[1], party[2] = party[2], party[1]
        phase = "partyMenu"
    end
    row = 1
    hooks["PC " .. (phase == "where" and "partyMenu" or phase)]()
end}
assert(pc.order_party({"b"}))
print("one switch", frame, "frames")
assert(phase == "menuClosed" and party[1].fp == "b")
