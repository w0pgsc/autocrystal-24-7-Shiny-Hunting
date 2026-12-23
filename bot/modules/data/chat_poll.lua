-- chat_poll.lua (lives in modules/data/)
-- The chat's polls, in the overlay's poll box:
--   !switchlead      who leads the party (M.LEAD)
--   !switchlocation  where the hunt goes next (M.PLACE)
--
-- One viewer typing the command opens the poll: up to spec.max things the
-- bot says may be picked now (env.options - data/hunt.lua's lead_info /
-- switch_info) and a last line for leaving it as it is; viewers type the
-- option's number, one vote each (the last one typed counts). After
-- cfg.window seconds the one with the most votes wins - asked of the hunt,
-- which does it after the battle it's in. Too few votes (under
-- cfg.min_votes), a tie or the last line: nothing changes. Then no new poll
-- for cfg.cooldown seconds (after a change) or cfg.retry (after none) - one
-- viewer can't keep the box on the stream. No poll opens while the bot
-- can't do it anyway (env.can false) - chat is told why, once every
-- cfg.note_gap seconds.
--
-- Plain functions on a state table - tested offline (tools/
-- test_chat_votes.lua); data/chat.lua drives it. Each call returns what to
-- do: {{say = "..."}, {request = <the option picked>}, {cancel = true}}.
-- M.view(s): the overlay's box (overlay/scene.html's "poll") or nil.

local M = {}

M.SHARED = {
    note_gap = 600,       -- s between two "can't now" lines
    pending_max = 900,    -- s the hunt may take to do what won
    shown = 30,           -- s the result stays on the stream
    blocked_retry = 300,  -- s after a winner the hunt couldn't do
}

-- What a poll is about: its commands, the box's words, its numbers, its lines.
-- say.stays(s): "... stays in front" - what's said when nothing changes.
M.LEAD = {
    id = "lead", key = "lead_next", commands = {switchlead = true, lead = true}, command_text = "!switchlead",
    question = "WHO LEADS?", keep = "NO CHANGE", max = 3, howto = "to pick the lead!",
    defaults = {window = 120, min_votes = 2, cooldown = 3600, retry = 900},
    say = {
        cooldown = "Chat asked for a new lead - the next poll opens in %s.",
        cant = "Chat asked for a new lead - not now: %s.",
        open = "Chat opened a poll - who leads? %s. Type the number within %s.",
        few = "The lead poll ended with %d vote%s (%d needed) - %s.",
        tie = "The lead poll ended in a tie - %s.",
        keep = "Chat voted for no change - %s.",
        win = "Chat voted %s into the lead (%d of %d votes) - after this battle.",
        late = "The lead poll's winner couldn't go in front - the bot was busy for too long.",
        blocked = "The lead poll's winner can't go in front - %s.",
        stays = function(s) return s.lead and (s.lead .. " stays in front") or "the lead stays" end,
    },
}
M.PLACE = {
    id = "place", key = "next", commands = {switchlocation = true, switch = true}, command_text = "!switchlocation",
    question = "WHERE NEXT?", keep = "STAY HERE", max = 3, howto = "to pick the spot!",
    defaults = {window = 180, min_votes = 5, cooldown = 7200, retry = 1800},
    say = {
        cooldown = "Chat asked to switch location - the next poll opens in %s.",
        cant = "Chat asked to switch location - not now: %s.",
        open = "Chat opened a poll - where next? %s. Type the number within %s.",
        few = "The location poll ended with %d vote%s (%d needed) - %s.",
        tie = "The location poll ended in a tie - %s.",
        keep = "Chat voted to stay - %s.",
        win = "Chat voted for %s (%d of %d votes) - moving on after this.",
        late = "The location poll's winner wasn't reached - the bot was busy for too long.",
        blocked = "The location poll's winner is off - %s.",
        stays = function(s) return s.lead and ("the hunt stays at " .. s.lead) or "the hunt stays here" end,
    },
}

function M.configure(s, cfg)
    for _, d in ipairs({M.SHARED, s.spec.defaults}) do
        for k, v in pairs(d) do
            local x = cfg and tonumber(cfg[k])
            s.cfg[k] = (x and x >= 0) and x or v
        end
    end
    s.cfg.min_votes = math.max(1, math.floor(s.cfg.min_votes))
    if s.cfg.window < 10 then s.cfg.window = 10 end
end

function M.new(cfg, spec)
    local s = {spec = spec or M.LEAD, cfg = {}, phase = "idle", seq = 0, nextAt = 0, noteAt = {}, options = {}, items = {}, votes = {}, choice = {}}
    M.configure(s, cfg)
    return s
end

local function span(seconds)
    seconds = math.max(0, math.floor(seconds + 0.5))
    if seconds >= 3600 then
        local h, m = seconds // 3600, (seconds % 3600 + 59) // 60
        if m == 60 then h, m = h + 1, 0 end
        return m > 0 and string.format("%dh %02dm", h, m) or string.format("%dh", h)
    end
    local m = math.max(1, (seconds + 59) // 60)
    return m == 1 and "1 minute" or (m .. " minutes")
end
M.span = span

local function note(s, now, kind, text, out)
    if now - (s.noteAt[kind] or -math.huge) < s.cfg.note_gap then return end
    s.noteAt[kind] = now
    out[#out + 1] = {say = text}
end

-- The options' names for the box (12 letters at most, capitals): as given -
-- with the level where two share a name (two Zubat in the party).
local function labels(items)
    local seen = {}
    for _, it in ipairs(items) do local n = tostring(it.name or "?"):upper(); seen[n] = (seen[n] or 0) + 1 end
    local out = {}
    for i, it in ipairs(items) do
        local n = tostring(it.name or "?"):upper()
        if seen[n] > 1 and it.level then n = n:sub(1, 12 - #(" L" .. it.level)) .. " L" .. it.level end
        out[i] = n:sub(1, 12)
    end
    return out
end

local function finish(s, now, wait)
    s.phase, s.resultAt = "done", now
    s.nextAt = now + wait
    s.dirty = true
end

-- A chat command (cmd without the "!", lower case - or just "1".."9") from
-- a viewer (user: an id of theirs that stays the same). env: {can, why,
-- options = {{name, level, ...}, ...}, lead = what it is now, in words}.
function M.command(s, now, user, cmd, env)
    local out, say = {}, s.spec.say
    if not user or user == "" then return out end
    local n = tonumber(tostring(cmd or ""):match("^([1-9])$"))
    if n then
        if s.phase == "open" and n <= #s.options and s.choice[user] ~= n then
            local was = s.choice[user]
            if was then s.votes[was] = s.votes[was] - 1 end
            s.choice[user] = n
            s.votes[n] = s.votes[n] + 1
            s.dirty = true
        end
        return out
    end
    if not s.spec.commands[cmd or ""] or s.phase ~= "idle" then return out end
    if now < s.nextAt then
        note(s, now, "cooldown", string.format(say.cooldown, span(s.nextAt - now)), out)
        return out
    end
    if not (env and env.can and env.options and #env.options > 0) then
        note(s, now, "cant", string.format(say.cant, (env and env.why) or "the bot isn't hunting right now"), out)
        return out
    end
    s.seq = s.seq + 1
    s.items = {}
    for i = 1, math.min(#env.options, s.spec.max) do s.items[i] = env.options[i] end
    s.options = labels(s.items)
    s.options[#s.options + 1] = s.spec.keep
    s.votes, s.choice = {}, {}
    for i = 1, #s.options do s.votes[i] = 0 end
    s.lead = env.lead
    s.phase, s.started, s.ends = "open", now, now + s.cfg.window
    s.result, s.resultAt, s.passedAt = nil, nil, nil
    s.dirty = true
    local list = {}
    for i, o in ipairs(s.options) do list[i] = i .. " " .. o end
    out[#out + 1] = {say = string.format(say.open, table.concat(list, ", "), span(s.cfg.window))}
    return out
end

-- Time passing: the poll's end, a winner never done, a result shown long enough.
function M.tick(s, now)
    local out, say = {}, s.spec.say
    if s.phase == "open" and now >= s.ends then
        local keep, total, best, ties = #s.options, 0, 0, 0
        for _, v in ipairs(s.votes) do total = total + v; if v > best then best = v end end
        local winner = nil
        for i, v in ipairs(s.votes) do if v == best then ties = ties + 1; winner = winner or i end end
        local stays = say.stays(s)
        if total < s.cfg.min_votes then
            s.result = keep
            finish(s, now, s.cfg.retry)
            out[#out + 1] = {say = string.format(say.few, total, total == 1 and "" or "s", s.cfg.min_votes, stays)}
        elseif ties > 1 then
            s.result = keep
            finish(s, now, s.cfg.retry)
            out[#out + 1] = {say = string.format(say.tie, stays)}
        elseif winner == keep then
            s.result = keep
            finish(s, now, s.cfg.retry)
            out[#out + 1] = {say = string.format(say.keep, stays)}
        else
            s.result = winner
            s.phase, s.passedAt = "passed", now
            s.dirty = true
            out[#out + 1] = {say = string.format(say.win, s.options[winner], best, total)}
            out[#out + 1] = {request = s.items[winner]}
        end
    elseif s.phase == "passed" and now - s.passedAt > s.cfg.pending_max then
        finish(s, now, s.cfg.blocked_retry)
        out[#out + 1] = {cancel = true}
        out[#out + 1] = {say = say.late}
    elseif s.phase == "done" and now - s.resultAt >= s.cfg.shown then
        s.phase = "idle"
        s.dirty = true
    end
    return out
end

-- The hunt did what won (ok) - or couldn't (why).
function M.answered(s, now, ok, why)
    local out = {}
    if s.phase ~= "passed" then return out end
    if ok then
        finish(s, now, s.cfg.cooldown)
    else
        finish(s, now, s.cfg.blocked_retry)
        out[#out + 1] = {say = string.format(s.spec.say.blocked, why or "the bot can't right now")}
    end
    return out
end

-- The box on the stream (nil: none): the overlay's poll - shares, the
-- winner's line once it's over.
function M.view(s)
    if s.phase == "idle" then return nil end
    local n = #s.options
    local votes = {}
    for i = 1, n do votes[i] = s.votes[i] or 0 end
    return {
        id = s.spec.id .. "-" .. s.seq .. "-" .. (s.started or 0), kind = "poll", question = s.spec.question,
        options = s.options, votes = votes, started = s.started, ends = s.ends,
        result = s.result and (s.result - 1) or nil,          -- (the page counts from 0)
        howto = {n == 2 and "Type 1 or 2" or ("Type 1 to " .. n), s.spec.howto},
        hint = n == 2 and "Type 1 or 2" or ("Type 1-" .. n .. " in chat"),
    }
end

-- What a restart must not forget: when the next poll may open ("next=" the
-- location's, "lead_next=" the lead's - a line each).
function M.keep(s) return string.format("%s=%d\n", s.spec.key, math.floor(s.nextAt or 0)) end
function M.restore(s, text)
    local n = tonumber(("\n" .. tostring(text or "")):match("\n" .. s.spec.key .. "=(%d+)"))
    if n then s.nextAt = n end
end

return M
