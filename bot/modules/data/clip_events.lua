-- Observe battleMode even for battles the walker leaves without calling fight.
local M = {}
local active, lastEnd, battle

function M.first_family(species, evos, stats, owned, history, overlay)
    local family = {[species] = true}
    repeat
        local changed = false
        for from, steps in pairs(evos) do
            for _, step in ipairs(steps) do
                local to = step[3]
                if family[from] ~= family[to] then
                    family[from], family[to], changed = true, true, true
                end
            end
        end
    until not changed
    for sp in pairs(family) do
        if stats.is_already_caught(sp) then return false end
    end
    for _, m in ipairs(owned) do
        if family[m.species] and m.shiny and m.realShiny ~= false then return false end
    end
    -- Legacy rows have no outcome. Conservatively avoid a second public Short.
    for _, rows in ipairs({history, overlay}) do
        for _, m in ipairs(rows) do
            if family[m.species] and m.caught ~= false then return false end
        end
    end
    return true
end

-- Anchor frames to the first frame of each wall-clock second.
local second, anchor
local function frame()
    return emu and emu.framecount and emu.framecount()
end

function M.stamp()
    local now, n = os.time(), frame()
    if anchor and n and now == second and n >= anchor and n - anchor < 60 then
        now = now + (n - anchor) / 60
    end
    return {time = now, frame = n}
end

-- BattleStartMessage.wild through the shiny-only call to Call_PlayBattleAnim.
-- English Crystal 1.0/1.1 and the local Eternal Crystal build.
local sites = {
    {0x3FCAA, "CD795A3013AFEACACF3E01E0E43E01EA89C6110101CD176E"},
    {0x3FDEB, "CD225B3013AFEACACF3E01E0E43E01EA89C611EBFFCDE06E"},
}

function M.register(mem)
    if not memory or not memory.read_bytes_as_binary_string then return end
    local read = memory.read_bytes_as_binary_string
    local ok, header = pcall(read, 0x141, 2, "ROM")
    if not ok or header ~= "TE" then return end
    for _, site in ipairs(sites) do
        local signature = site[2]:gsub("..", function(h) return string.char(tonumber(h, 16)) end)
        local matched, bytes = pcall(read, site[1], #signature, "ROM")
        if matched and bytes == signature then
            mem.RegisterROMHook(site[1] + #signature - 3, function()
                if active and not battle.sparkle then battle.sparkle = M.stamp() end
            end, "Wild shiny animation")
            return
        end
    end
end

function M.tick()
    local now = os.time()
    if now ~= second then
        anchor = second and now == second + 1 and frame() or nil
        second = now
    end
    local state = package.loaded["data.game_state"]
    if not state then return end
    local nowActive = state.in_battle()
    if nowActive == active then return end
    if nowActive then
        battle = {battle_start = M.stamp(), prev_battle_end = lastEnd}
    elseif active then
        lastEnd = M.stamp()
        battle.battle_end = lastEnd
    end
    active = nowActive
end

function M.ball(at)
    if battle and not battle.first_ball then battle.first_ball = at end
end

function M.confirm()
    if battle and not battle.caught then battle.caught = M.stamp() end
end

function M.write(path, lines, outcome)
    if battle and outcome ~= "received" then
        -- The result callback follows the dex and nickname screens. Ownership
        -- can also confirm a catch if the text passed between fighter polls.
        if outcome == "caught" then M.confirm() else battle.caught = nil end
        if not battle.sparkle then
            -- Estimated intro duration when no verified hook fired.
            local start = battle.battle_start
            battle.sparkle = {time = start.time + 3, frame = start.frame and start.frame + 180}
        end
        battle.battle_end = battle.battle_end or M.stamp()
        lastEnd = battle.battle_end
        for _, key in ipairs({"prev_battle_end", "battle_start", "sparkle", "first_ball", "caught", "battle_end"}) do
            local stamp = battle[key]
            if stamp then
                lines[#lines + 1] = key .. "=" .. stamp.time
                if stamp.frame then lines[#lines + 1] = key .. "_frame=" .. stamp.frame end
            end
        end
    end
    local f = io.open(path .. ".part", "w")
    if not f then return end
    f:write(table.concat(lines, "\n"), "\n")
    f:close()
    os.rename(path .. ".part", path)
end

return M
