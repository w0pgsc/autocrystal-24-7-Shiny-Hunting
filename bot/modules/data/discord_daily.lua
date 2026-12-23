-- discord_daily.lua (lives in data/)
-- The #daily-log channel's message, once a day after midnight, for the day
-- that ended:
--
--   card 1  "📊 Daily log · Thu 19 Nov 2026" over the spinning shiny
--           Teddiursa (data/sprites/daily_teddy_280.gif)
--   card 2  ONE box: LAST 24 HOURS, RAREST MOMENTS, ALL TIME.
--
-- Colours by rarity:
--   1 in 50,000+  red      1 in 10,000+  pink (the box has no purple)
--   1 in 2,000+   blue     1 in 500+     green
-- Shinies stay gold; money and EXP made are green. No dark-grey text - only the box's frame.
-- Best / worst DVs: at ~34,000 encounters a day the day's best is 58+ every
-- day, so only 60/0 (red), 59/1 (pink), 58/2 (blue) are coloured.
--
-- Sent through discord_relay.ps1 like the shiny channel: POST
-- /send?ch=daily&key=<id>; the webhook is the launcher's
-- "play_discord_daily" setting. M.build(day) is plain (tested offline).

local M = {}

M.PORT = 5020
M.CHANNEL = "daily"
M.http = nil            -- (tests: a stand-in for comm.httpPost)
M.GREEN = 0x8BC34A
M.ICON = "daily_teddy_280.gif"
M.SPACER = "spacer_280.png"
M.FOOTER = "24/7 Shiny Hunting"
M.MOMENTS_SHOWN = 5     -- (rare moments of these kinds share one line when there's more than one)
M.GROUPED = {["SHINY"] = true, ["ALMOST SHINY"] = true, ["FOUR OF A KIND"] = true, ["PERFECT DVS"] = true, ["0/0/0/0 DVS"] = true, ["POKERUS"] = true}
-- (short names in the 24-letter box)
M.SHORT = {["FOUR OF A KIND"] = "4 OF A KIND"}
-- (a shiny in the card's shiny yellow, not its odds' colour - and first of
-- the same odds, before an almost shiny)
M.EVENT_COLOUR = {["SHINY"] = "yellow"}
M.LEVEL_LINES = 2     -- (EXP FROM JOEY's "+0.3 LV BUTTERFREE" lines)

local ESC = "\27"
local A = {grey = "30", red = "31", green = "32", yellow = "33", blue = "34", pink = "35", cyan = "36", white = "37"}
local function c(col, s) if not col then return s end return ESC .. "[" .. A[col] .. "m" .. s .. ESC .. "[0m" end
local function width(s)
    local plain = s:gsub(ESC .. "%[[%d;]*m", "")
    return utf8 and utf8.len(plain) or #plain
end

function M.commas(n)
    local s = tostring(math.floor(n or 0))
    local neg = s:sub(1, 1) == "-"
    if neg then s = s:sub(2) end
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
    return (neg and "-" or "") .. out
end

-- The rarity colour of "1 in oneIn" (nil: not rare enough to show).
function M.tier(oneIn)
    oneIn = tonumber(oneIn) or 0
    if oneIn >= 50000 then return "red" elseif oneIn >= 10000 then return "pink"
    elseif oneIn >= 2000 then return "blue" elseif oneIn >= 500 then return "green" end
    return nil
end
-- A DV sum's colour (best / worst of the day): only the ones that aren't everyday.
function M.dv_colour(sum)
    sum = tonumber(sum)
    if not sum then return nil end
    if sum == 60 or sum == 0 then return "red" elseif sum == 59 or sum == 1 then return "pink"
    elseif sum == 58 or sum == 2 then return "blue" end
    return nil
end

local BOX = 26
local W = BOX - 2       -- (a row's letters: label, gap, value)
local function rule(left, title, right)
    if not title then return c("grey", left .. string.rep("─", BOX) .. right) end
    return c("grey", left .. "─ ") .. c("white", title) .. c("grey", " " .. string.rep("─", BOX - width(title) - 3) .. right)
end
-- One box of sections, {{title, lines}, ...}: each title drawn into the
-- line above it, an empty row between them (the shiny card's way).
local function boxed(sections)
    local out = {}
    local function row(l) out[#out + 1] = c("grey", "│") .. " " .. l .. string.rep(" ", math.max(0, BOX - 1 - width(l))) .. c("grey", "│") end
    for i, sec in ipairs(sections) do
        if i > 1 then row("") end
        out[#out + 1] = rule(i == 1 and "┌" or "├", sec[1], i == 1 and "┐" or "┤")
        for _, l in ipairs(sec[2]) do row(l) end
    end
    out[#out + 1] = rule("└", nil, "┘")
    return "```ansi\n" .. table.concat(out, "\n") .. "\n```"
end
-- (label left, value right; a value too long for one row goes under the label)
local function lr(label, value, col)
    value = tostring(value)
    local gap = W - width(label) - width(value)
    -- (one letter more fits, right against the box's edge: LONGEST STREAK 21 GEODUDE)
    if gap < 1 and width(label) + 1 + width(value) <= BOX - 1 then gap = 1 end
    if gap < 1 then return {label, string.rep(" ", math.max(1, W - width(value))) .. c(col, value)} end
    return {label .. string.rep(" ", gap) .. c(col, value)}
end
local function add(lines, rows) for _, r in ipairs(rows) do lines[#lines + 1] = r end end
-- (names wrapped to the box, indented two)
local function wrapped(words, col, sep)
    local out, cur = {}, ""
    for i, w in ipairs(words) do
        local piece = (cur == "" and "" or sep) .. w
        if cur ~= "" and 2 + width(cur) + width(piece) > W then out[#out + 1] = "  " .. c(col, cur); cur = w
        else cur = cur .. piece end
        if i == #words and cur ~= "" then out[#out + 1] = "  " .. c(col, cur) end
    end
    return out
end

-- The LAST 24 HOURS rows. day: encounters, shinies, shinyNames {..}, almost,
-- quads, perfect, zero, best/worst {sum, name}, streak {n, name, oneIn},
-- money, exp.
function M.day_lines(d)
    local lines = {}
    add(lines, lr("ENCOUNTERS", M.commas(d.encounters or 0)))
    local sh = d.shinies or 0
    add(lines, lr("SHINIES", M.commas(sh), sh > 0 and "yellow" or nil))
    if sh > 0 and d.shinyNames and #d.shinyNames > 0 then
        local up = {}
        for i, n in ipairs(d.shinyNames) do up[i] = tostring(n):upper() end
        add(lines, wrapped(up, "yellow", " · "))
    end
    add(lines, lr("ALMOST SHINY", M.commas(d.almost or 0), (d.almost or 0) > 0 and M.tier(8192) or nil))
    add(lines, lr("FOUR OF A KIND", M.commas(d.quads or 0), (d.quads or 0) > 0 and M.tier(65536 / 14) or nil))
    local p, z = d.perfect or 0, d.zero or 0
    add(lines, lr("PERFECT · 0/0/0/0", p .. " · " .. z, (p + z) > 0 and "red" or nil))
    for _, k in ipairs({{"BEST DVS", d.best}, {"WORST DVS", d.worst}}) do
        local v = k[2]
        if v and v.sum then add(lines, lr(k[1], string.format("%d/60 %s", v.sum, tostring(v.name or "?"):upper()), M.dv_colour(v.sum))) end
    end
    local s = d.streak
    if s and (s.n or 0) >= 3 then add(lines, lr("LONGEST STREAK", string.format("%d %s", s.n, tostring(s.name or "?"):upper()), M.tier(s.oneIn))) end
    add(lines, lr("MONEY MADE", "+¥" .. M.commas(d.money or 0), (d.money or 0) > 0 and "green" or nil))
    if d.berries then
        add(lines, lr("BERRIES", string.format("+%s · %s TOTAL", M.commas(d.berries), M.commas(d.berriesTotal or d.berries)),
            d.berries > 0 and "green" or nil))
    end
    add(lines, lr("EXP FROM JOEY", "+" .. M.commas(d.exp or 0), (d.exp or 0) > 0 and "green" or nil))
    -- the two that got most, a tenth of a level or more
    local shown = 0
    for _, g in ipairs(d.expLevels or {}) do
        if shown >= M.LEVEL_LINES then break end
        if (tonumber(g.levels) or 0) >= 0.05 then
            local lv = tonumber(g.level)
            lines[#lines + 1] = "  " .. c("green", string.format("+%.1f LV %s%s", g.levels, tostring(g.name or "?"):upper(),
                (lv and lv > 0) and string.format(" (%d)", lv) or ""))
            shown = shown + 1
        end
    end
    return lines
end

-- The ALL TIME rows. t: encounters, shinies, phase {caught, total}, hours,
-- since.
function M.total_lines(t)
    local lines = {}
    add(lines, lr("ENCOUNTERS", M.commas(t.encounters or 0)))
    add(lines, lr("TOTAL SHINIES", M.commas(t.shinies or 0), (t.shinies or 0) > 0 and "yellow" or nil))
    local ph = t.phase
    if ph and (tonumber(ph.total) or 0) > 0 then
        lines[#lines + 1] = "CURRENT PHASE"
        add(lines, lr("NEEDED SHINIES", string.format("%d/%d", tonumber(ph.caught) or 0, ph.total)))
    end
    add(lines, lr("HOURS HUNTED", M.commas(t.hours or 0)))
    local since = t.since or 0
    add(lines, lr("SINCE LAST SHINY", M.commas(since), "yellow"))
    -- (how many hunts last this long: the chance of no shiny in that many)
    if since >= 1000 then
        local pct = math.floor(100 * (1 - 1 / 8192) ^ since + 0.5)
        lines[#lines + 1] = string.format("%d%% OF HUNTS GO SO LONG", math.max(1, pct))
    end
    return lines
end

-- RAREST MOMENTS, the box's middle section: the five rarest, each
-- two rows - what happened and its odds in its rarity's colour, then which
-- Pokemon in white. The same kind more than once (~34,000 encounters a day
-- bring about 4 almost shinies and 7 four of a kinds): one entry, "×6",
-- the names under it; streaks stay one each. moments: {oneIn, event
-- ("PERFECT DVS"), detail ("GEODUDE 15/15/15/15")}. nil when the day had none.
function M.moment_lines(moments)
    local list = {}
    for _, m in ipairs(moments or {}) do if M.tier(m.oneIn) then list[#list + 1] = m end end
    if #list == 0 then return nil end
    local groups, byEvent = {}, {}
    for _, m in ipairs(list) do
        local g = M.GROUPED[m.event] and byEvent[m.event]
        if g then g.items[#g.items + 1] = m
        else
            g = {event = m.event, oneIn = m.oneIn, items = {m}}
            groups[#groups + 1] = g
            if M.GROUPED[m.event] then byEvent[m.event] = g end
        end
    end
    table.sort(groups, function(a, b)
        if (a.oneIn or 0) ~= (b.oneIn or 0) then return (a.oneIn or 0) > (b.oneIn or 0) end
        return (M.EVENT_COLOUR[a.event] and 1 or 0) > (M.EVENT_COLOUR[b.event] and 1 or 0)
    end)
    local lines = {}
    for i = 1, math.min(#groups, M.MOMENTS_SHOWN) do
        local g = groups[i]
        local col = M.EVENT_COLOUR[g.event] or M.tier(g.oneIn)
        local ev = M.SHORT[g.event] or g.event
        local odds = "1 IN " .. M.commas(g.oneIn)
        local gap = W - width(ev) - width(odds)
        if gap < 1 and width(ev) + 1 + width(odds) <= BOX - 1 then gap = 1 end
        if gap >= 1 then lines[#lines + 1] = c(col, ev) .. string.rep(" ", gap) .. c(col, odds)
        else
            lines[#lines + 1] = c(col, ev)
            lines[#lines + 1] = string.rep(" ", math.max(1, W - width(odds))) .. c(col, odds)
        end
        if #g.items > 1 then
            -- (the names, each once with its count: GEODUDE ×4 · HOPPIP · SPEAROW)
            local order, n = {}, {}
            for _, m in ipairs(g.items) do
                local nm = tostring(m.detail or "?"):match("^(%S+)") or "?"
                if not n[nm] then order[#order + 1] = nm end
                n[nm] = (n[nm] or 0) + 1
            end
            table.sort(order, function(a, b) if n[a] ~= n[b] then return n[a] > n[b] end return a < b end)
            for k, nm in ipairs(order) do order[k] = n[nm] > 1 and (nm .. " ×" .. n[nm]) or nm end
            add(lines, wrapped(order, "white", " · "))
        else
            add(lines, wrapped({tostring(g.items[1].detail or "")}, "white", " "))
        end
    end
    return lines
end

-- OVER THE ODDS: each species that reached a new whole
-- number of times its shiny odds in the day, from 5x - its highest step,
-- and the chance to go that long. The most over the odds first, at most ODDS_SHOWN.
-- Its colour by rarity as the moments (yellow below green's 1 in 500).
-- odds: {name, x, oneIn}. nil when none.
M.ODDS_SHOWN = 5
-- (a chance as the stream says it: "0.7%", "1.8%", "0.09%", "0.006%" -
-- two figures that aren't 0, at most; "<0.001%" past that)
function M.pct(oneIn)
    local p = 100 / math.max(1, tonumber(oneIn) or 1)
    if p >= 10 then return string.format("%.0f%%", p) elseif p >= 0.1 then return string.format("%.1f%%", p)
    elseif p >= 0.01 then return string.format("%.2f%%", p) elseif p >= 0.001 then return string.format("%.3f%%", p) end
    return "<0.001%"
end
function M.odds_lines(odds)
    local list = {}
    for _, o in ipairs(odds or {}) do if tonumber(o.x) and tonumber(o.oneIn) then list[#list + 1] = o end end
    if #list == 0 then return nil end
    table.sort(list, function(a, b) if a.x ~= b.x then return a.x > b.x end return tostring(a.name) < tostring(b.name) end)
    local lines = {}
    for i = 1, math.min(#list, M.ODDS_SHOWN) do
        local o = list[i]
        local col = M.tier(o.oneIn) or "yellow"
        local head = string.format("%s %dX", tostring(o.name), o.x)
        local hunts, pct = "1 IN " .. M.commas(o.oneIn) .. " HUNTS", "(" .. M.pct(o.oneIn) .. ")"
        if width(hunts) + 1 + width(pct) <= W - 2 then
            add(lines, lr(c(col, head), hunts .. " " .. pct, col))
        else
            -- (too long for one row: the % up on the name's row - the box
            -- would break otherwise; CHARMELEON 12X, 1 IN 162,755 HUNTS)
            add(lines, lr(c(col, head), pct, col))
            lines[#lines + 1] = string.rep(" ", math.max(1, W - width(hunts))) .. c(col, hunts)
        end
    end
    return lines
end

-- The card's text: one box - LAST 24 HOURS, RAREST MOMENTS (when the day
-- had any), OVER THE ODDS (when a species reached a new step), ALL TIME.
function M.text(d)
    local sections = {{"LAST 24 HOURS", M.day_lines(d)}}
    local m = M.moment_lines(d.moments)
    if m then sections[#sections + 1] = {"RAREST MOMENTS", m} end
    local o = M.odds_lines(d.odds)
    if o then sections[#sections + 1] = {"OVER THE ODDS", o} end
    sections[#sections + 1] = {"ALL TIME", M.total_lines(d.total or {})}
    return boxed(sections)
end

-- JSON
local function esc(s)
    s = tostring(s)
    return (s:gsub('[%c"\\]', function(ch)
        if ch == '"' then return '\\"' elseif ch == "\\" then return "\\\\" elseif ch == "\n" then return "\\n"
        elseif ch == "\r" then return "\\r" elseif ch == "\t" then return "\\t" end
        return string.format("\\u%04x", ch:byte())
    end))
end
local function str(s) return '"' .. esc(s) .. '"' end

-- "Thu 19 Nov 2026" for "2026-11-19".
function M.date_text(day)
    local y, m, dd = tostring(day or ""):match("^(%d+)-(%d+)-(%d+)$")
    if not y then return tostring(day or "") end
    return os.date("%a %d %b %Y", os.time({year = tonumber(y), month = tonumber(m), day = tonumber(dd), hour = 12}))
end

-- The whole message, as JSON. d: day (YYYY-MM-DD), the day's numbers (see
-- M.day_lines), moments, more, total (M.total_lines), footer, timestamp.
function M.build(d)
    local card1 = string.format('{"color":%d,"author":{"name":%s},"image":{"url":%s}}',
        M.GREEN, str("📊 Daily log · " .. M.date_text(d.day)), str("attachment://" .. M.ICON))
    local card2 = string.format('{"color":%d,"description":%s,"image":{"url":%s},"footer":{"text":%s},"timestamp":%s}',
        M.GREEN, str(M.text(d)), str("attachment://" .. M.SPACER), str(d.footer or M.FOOTER),
        str(d.timestamp or os.date("!%Y-%m-%dT%H:%M:%SZ")))
    -- (no pings: nobody is mentioned)
    return '{"embeds":[' .. card1 .. "," .. card2 .. '],"allowed_mentions":{"parse":[]}}'
end

-- Sends a built message (JSON). Returns the relay's answer ("sent", "off: ...",
-- "failed", "refused: ...") or nil (no relay).
function M.send_json(key, json)
    -- (as a file for the relay when it takes them - data/discord_spool.lua)
    local Spool = package.loaded["data.discord_spool"]
    if Spool and Spool.DIR and not M.http then return Spool.put("send", M.CHANNEL, key, json) end
    local post = M.http or (comm and comm.httpPost)
    if not post then return nil end
    local url = string.format("http://127.0.0.1:%d/send?ch=%s&key=%s", M.PORT, M.CHANNEL, key)
    local ok, reply = pcall(post, url, json)
    return ok and reply or nil
end

return M
