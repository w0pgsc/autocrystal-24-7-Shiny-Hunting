-- Called under pcall at frame end. Play reloads its modules on each Start.
local M = {}
local elapsed, stand = 0, nil
local battle_transition = 210
local minute = 60 * 60
local limit = 200000

local function report(s, frames, passed, ongoing)
    local world = package.loaded["data.world"]
    local map = world and world.data and world.map(s.map)
    local details = {tostring(s.say or "(no play message)"):gsub("[\r\n]+", " "):sub(1, 2000)}
    -- (what the game itself held the player for: a call, or any script -
    -- a stand with none of these and no thinking is the bot's own wait)
    if s.call then details[#details+1] = "phone call"
    elseif s.script then details[#details+1] = "script" end
    if s.text then details[#details+1] = "text box" end
    if s.menu then details[#details+1] = "menu" end
    if passed > s.base then
        details[#details+1] = ("thinking %d frames"):format(passed - s.base)
    end
    -- (the walker's last word: the move it tries or what it waits for, the
    -- tile, how that move's tries went, and whether someone stands there)
    if s.doing then
        details[#details+1] = ("walker's last: %s%s%s"):format(s.doing.what,
            s.doing.x and (" (%s,%s)"):format(s.doing.x, s.doing.y) or "", s.person and " - someone stands there" or "")
    end
    if s.trail then details[#details+1] = "last moves: " .. s.trail end
    if ongoing then details[#details+1] = ("still standing, %d s"):format(frames // 60) end
    local line = ("%s %.1f s standing on %s %d,%d - %s\n"):format(
        os.date("%Y-%m-%d %H:%M:%S", s.time), frames / 60,
        map and map.name or s.map, s.x, s.y, table.concat(details, ", "))
    local path = require("data.paths").log_path("stood_still.txt")
    local f = io.open(path, "ab")
    if not f then return end
    if (f:seek("end") or 0) + #line >= limit then
        f:close()
        f = io.open(path, "wb")
    end
    if f then f:write(line); f:close() end
end

function M.tick(running)
    if not running then elapsed, stand = 0, nil; return end
    elapsed = elapsed + 1
    if elapsed < minute or elapsed % 30 ~= 0 then return end

    local loaded = package.loaded
    local state, budget = loaded["data.game_state"], loaded["data.frame_budget"]
    local passed = budget and budget.passed or 0
    local battle = state and state.in_battle()
    local w = state and not battle and state.overworld() and state.where()
    if stand then
        local frames = elapsed - stand.start
        if not w or w.map ~= stand.map or w.x ~= stand.x or w.y ~= stand.y then
            local old = stand
            stand = nil
            -- The encounter animation starts before battle mode is set.
            if battle then frames = frames - battle_transition end
            if frames >= 180 then report(old, frames, passed, false) end
        end
    end
    if not w then return end
    if not stand then
        stand = {map=w.map, x=w.x, y=w.y, start=elapsed, time=os.time(), base=passed}
    end
    stand.say = AutocrystalLastSay
    local button, screen = loaded["data.button_wait"], loaded["data.screen"]
    stand.text = stand.text or (button and button.waiting())
    stand.menu = stand.menu or (screen and screen.menu_waiting())
    local walker = loaded["data.walker"]
    stand.call = stand.call or (walker and walker.callAt and walker.callAt >= stand.time) or nil
    stand.script = stand.script or (state.script_running and state.script_running()) or nil
    local frames = elapsed - stand.start
    -- (a real stand only - the people are some RAM reads - and what it was
    -- at the last look, before the player moved on)
    if frames >= 120 and walker and walker.doing then
        stand.doing = walker.doing
        if walker.trail_text and not stand.trail then
            local text = walker.trail_text()
            stand.trail = text ~= "" and text:sub(-160) or nil
        end
        if stand.doing.x and stand.doing.map == w.map and state.people then
            stand.person = stand.person or state.people()[stand.doing.x .. "," .. stand.doing.y]
        end
    end
    if frames > 0 and frames % minute == 0 then report(stand, frames, passed, true) end
end

return M
