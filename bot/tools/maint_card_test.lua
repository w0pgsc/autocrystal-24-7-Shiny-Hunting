-- Run from the repository root with Lua 5.4.
-- The stream's maintenance card after a Start (bot/launcher.lua, Linux):
-- off only once the overlay has its numbers AND the bot plays again - its
-- first step, or a battle - or after PLAYING_WAIT seconds at the latest. The lines
-- themselves, cut out of the launcher (it needs BizHawk's forms to load).
local f = assert(io.open("bot/launcher.lua", "r"))
local text = f:read("a")
f:close()
local a = assert(text:find("\nmaintOffPending = false\n", 1, true), "the card's lines moved")
local b = assert(text:find("\nlocal fe_frame_beat", a, true), "the card's lines moved")
local now, written, card, shown = 1000, {}, "on", nil
local walker, state = {stepsTaken = 40}, {in_battle = function() return false end}
local overlay = {INBOX = true, maint = function(v) card = v == nil and "off" or "on" end}
local feed = {}
local env = setmetatable({
    package = {loaded = {["data.walker"] = walker, ["data.game_state"] = state, ["data.overlay"] = overlay, ["data.overlay_feed"] = feed}},
    os = {time = function() return now end, date = function() return "2026-12-21 20:00:00" end},
    io = {open = function(path, mode)
        return {write = function(_, ...) written[#written + 1] = path .. ": " .. table.concat({...}) end, close = function() end}
    end},
    Paths = {log_path = function(name) return "logs/" .. name end},
    show_maint = function(on) shown = on end,
}, {__index = _G})
local chunk = assert(load(text:sub(a + 1, b) .. "\nreturn fe_maint_inbox", "launcher's card lines", "t", env))
local tick = chunk()
local function frames(n, seconds)
    for _ = 1, n do tick() end
    now = now + (seconds or 0)
end
-- Nothing pending: nothing happens.
frames(3)
assert(card == "on" and #written == 0)
-- A Start: the overlay isn't up yet, the bot thinks - the card stays.
env.maintOffPending = true
frames(5, 10)
assert(card == "on")
feed.last_state = {}
frames(5, 10)
assert(card == "on" and #written == 0, "the card went off before the bot's first step")
-- (steps from before this Start don't count: the walker's count goes on)
frames(5, 20)
assert(card == "on")
-- Its first step: logs/playing.txt says so, the card goes 3 s later.
walker.stepsTaken = 41
frames(2)
assert(#written == 1 and written[1]:find("^logs/playing.txt: 2026%-12%-21 20:00:00"), written[1])
assert(card == "on")
frames(1, 3)
frames(1)
assert(card == "off" and shown == false and env.maintOffPending == false)
-- A Start into a battle (no step): playing.
card, written, shown = "on", {}, nil
env.maintOffPending = true
state.in_battle = function() return true end
frames(2, 4)
frames(1)
assert(card == "off" and #written == 1)
state.in_battle = function() return false end
-- A bot that doesn't walk (a fishing spot, a wait): off after 120 s at the latest.
card, written = "on", {}
env.maintOffPending = true
frames(3, 119)
frames(1)
assert(card == "on")
frames(1, 2)
frames(1, 4)
frames(1)
assert(card == "off" and #written == 1, "the card stayed on")
-- A walker loaded anew (its count back at 0): its first step counts.
card, written = "on", {}
walker.stepsTaken = 0
env.maintOffPending = true
frames(3, 5)
assert(card == "on")
walker.stepsTaken = 1
frames(1, 4)
frames(1)
assert(card == "off")
-- A run that ends before it played (an error: the "a problem" card is on, and
-- the launcher clears maintOffPending): never off over the stopped game, and
-- the next Start counts its own 120 s.
card, written = "on", {}
env.maintOffPending = true
frames(2, 5)
assert(text:find("local okRun, ok, reason, summary = pcall%(run_supervised.-\n%s+maintOffPending = false"), "a run's end doesn't clear the card's off")
env.maintOffPending = false
frames(3, 200)
assert(card == "on" and #written == 0)
env.maintOffPending = true
frames(2, 60)
frames(2)
assert(card == "on" and #written == 0, "the 120 s counted from the run before")
print("maint_card_test passed")
