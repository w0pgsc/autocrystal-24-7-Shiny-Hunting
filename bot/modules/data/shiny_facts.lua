-- shiny_facts.lua (lives in data/)
-- What the shiny history says:
--
--   at a shiny   the run of one species, counted, with its odds
--                (M.on_shiny, M.run_line)
--   facts        seven for the launcher's rotation, and the longest run
--                once one reaches 3 (M.next_shiny ... M.longest_run)
--
-- Every shiny has the same 1 in 8,192, so the chance a shiny is a Geodude
-- is Geodude's share of what's met: a run of n costs share^(n-1) (the
-- first one is free). The share is the one met over the run's own hunts
-- (counted between shinies, M.SHARE_MIN or more), else the table where the
-- bot is now, else the whole run's.
--
-- Kept in the launcher's records (rec, play_records.txt; key=value, the
-- values read back as strings):
--   shinyRunSp, shinyRunN      the run going on: its species, its length
--   shinyRunX, shinyRunT       its species met over its hunts, and all met
--                              (X -1: not known - a run from before this)
--   shinyRunMax, shinyRunMaxSp the longest run so far
--   shinySnapT, shinySnap      the encounters at the last shiny: all, and
--                              each species' ("id:n,id:n")
--   shinyFast                  the fastest shiny "n|species|time"
--   shinyBestDay               the most shinies in a day "n|YYYY-MM-DD"
-- (the fastest and the best day kept there too: the history keeps 500)
--
-- Plain Lua, no BizHawk: tested offline.

local M = {}

M.ODDS = 8192
M.SHARE_MIN = 1000      -- encounters a run's own share needs, else the table here
M.LONG_RUN = 3          -- the longest-run fact from this long on
M.FAST_UNDER = 1000     -- "came in under 1,000 encounters"
M.SLOW_OVER = 16384     -- "took over 16,384" (twice the odds)

local function commas(n)
    local s = tostring(math.floor((tonumber(n) or 0) + 0.5))
    while true do
        local t, k = s:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
        s = t
        if k == 0 then return s end
    end
end
M.commas = commas
local function dry(n) return (1 - 1 / M.ODDS) ^ n end
local function one_in(p) return commas(1 / p) end
local function pct(p)
    p = p * 100
    if p >= 0.95 then return string.format("%d%%", math.floor(p + 0.5)) end
    return string.format("%.1f%%", p)
end
local function plural(n, word) return string.format("%d %s%s", n, word, n == 1 and "" or "s") end
local function ago(s)
    s = math.max(0, s)
    return s < 3600 and plural(math.max(1, s // 60), "minute") or s < 172800 and plural(s // 3600, "hour") or plural(s // 86400, "day")
end
local function article(name) return tostring(name):match("^[AEIOUaeiou]") and "an" or "a" end
local function name_of(ctx, sp)
    if sp == nil then return "Egg" end
    return (ctx and ctx.name and ctx.name(sp)) or ("#" .. tostring(sp))
end
-- "Friday, November 13"
local function date_text(t) return os.date("%A, %B ", t) .. tostring(tonumber(os.date("%d", t))) end

local function snap_of(s)
    local t = {}
    for a, b in tostring(s or ""):gmatch("(%d+):(%d+)") do t[tonumber(a)] = tonumber(b) end
    return t
end
local function snap_text(enc)
    local parts = {}
    for sp, n in pairs(enc or {}) do
        if tonumber(sp) and tonumber(n) then parts[#parts + 1] = math.floor(sp) .. ":" .. math.floor(n) end
    end
    table.sort(parts)
    return table.concat(parts, ",")
end

-- The history (newest first) is what counts: a 1.2.0 mode records its
-- shinies itself (Stats.record_shiny), not through the launcher. The run
-- going on: its species, length and encounters (nil: none / an egg).
function M.leading(entries)
    entries = entries or {}
    local sp = entries[1] and entries[1].species
    if not sp then return nil, 0, 0 end
    local n, t = 0, 0
    while entries[n + 1] and entries[n + 1].species == sp do
        n = n + 1
        t = t + (tonumber(entries[n].encounters) or 0)
    end
    return sp, n, t
end
-- The longest run in the history: its length and species.
function M.longest(entries)
    entries = entries or {}
    local best, bestSp, cur = 0, nil, 0
    for i = #entries, 1, -1 do
        local e = entries[i]
        cur = (e.species and entries[i + 1] and entries[i + 1].species == e.species) and cur + 1 or 1
        if e.species and cur > best then best, bestSp = cur, e.species end
    end
    return best, bestSp
end
-- The kept run, checked against the history's: one that doesn't match
-- (from before this was built, or a shiny the launcher didn't see) starts
-- over from the history, its species met not known (X -1).
function M.seed(rec, entries)
    local sp, n, t = M.leading(entries)
    if tonumber(rec.shinyRunSp) ~= sp or (tonumber(rec.shinyRunN) or 0) ~= n then
        rec.shinyRunSp, rec.shinyRunN, rec.shinyRunX, rec.shinyRunT = sp or "", n, -1, t
    end
    local best, bestSp = M.longest(entries)
    if best > (tonumber(rec.shinyRunMax) or 0) then rec.shinyRunMax, rec.shinyRunMaxSp = best, bestSp end
end

-- The species' share for a run of it: its own hunts', the table here's
-- (hereOdds, %), or the whole run's.
local function share_of(rec, species, total, enc, hereOdds)
    local x, t = tonumber(rec.shinyRunX) or -1, tonumber(rec.shinyRunT) or 0
    if x >= 0 and t >= M.SHARE_MIN then return x / t end
    if tonumber(hereOdds) and hereOdds > 0 then return hereOdds / 100 end
    local n = tonumber((enc or {})[species])
    if n and total > 0 then return n / total end
    return nil
end

-- A shiny: called with Stats counting the encounter already and the
-- history not yet (seeded from the shinies before it). phase: the
-- encounters it took (this one in them); total, enc: Stats'
-- totalEncounters and speciesEncounters; hereOdds: the species' % where
-- the bot is (nil: not known). Returns {n, share} for M.run_line.
function M.on_shiny(rec, species, phase, total, enc, hereOdds, entries)
    M.seed(rec, entries)
    total, enc, phase = tonumber(total) or 0, enc or {}, tonumber(phase) or 0
    -- (this hunt's species met: since the last shiny's snapshot - one that
    -- spans this hunt only; a shiny recorded elsewhere leaves it older)
    local huntX = nil
    local snapT = tonumber(rec.shinySnapT)
    if snapT and species and math.abs((total - snapT) - phase) <= 5 then
        local x = (tonumber(enc[species]) or 0) - (snap_of(rec.shinySnap)[species] or 0)
        if x >= 0 then huntX = x end
    end
    if species and tonumber(rec.shinyRunSp) == species then
        rec.shinyRunN = (tonumber(rec.shinyRunN) or 1) + 1
        local x = tonumber(rec.shinyRunX) or -1
        rec.shinyRunX = (x >= 0 and huntX) and (x + huntX) or -1
        rec.shinyRunT = (tonumber(rec.shinyRunT) or 0) + phase
    else
        rec.shinyRunSp, rec.shinyRunN, rec.shinyRunX, rec.shinyRunT = species or "", 1, huntX or -1, phase
    end
    local n = tonumber(rec.shinyRunN) or 1
    if species and n > (tonumber(rec.shinyRunMax) or 0) then rec.shinyRunMax, rec.shinyRunMaxSp = n, species end
    rec.shinySnapT, rec.shinySnap = total, snap_text(enc)
    -- (the fastest shiny, kept beyond the history's 500)
    local fast = tonumber(tostring(rec.shinyFast or ""):match("^(%d+)|"))
    if species and phase >= 1 and (not fast or phase < fast) then
        rec.shinyFast = string.format("%d|%d|%d", phase, species, os.time())
    end
    return {n = n, share = species and share_of(rec, species, total, enc, hereOdds) or nil}
end

-- The line said at a shiny of the same species as the one before: the
-- history's "again" line (again: data/shiny_history.lua) with the chance,
-- or from 3 on how many - "in a row" only for encounters back to back
-- (2026-12-03), so shinies are "the last 3 shinies were all Geodude".
-- A species that's nearly all the bot meets gets no odds.
function M.run_line(name, run, again)
    if not run or (run.n or 0) < 2 then return again end
    local s = run.share
    local odds = s and s > 0 and s <= 0.9
    if run.n == 2 then
        if not odds then return again end
        return string.format("%s %s is %s of what we meet - 1 in %s.", again, name, pct(s), one_in(s))
    end
    local head = string.format("Shiny %s again - the last %d shinies were all %s!", name, run.n, name)
    if not odds then return head end
    return string.format("%s It's %s of what we meet, so 1 in %s.", head, pct(s), one_in(s ^ (run.n - 1)))
end

-- ===== facts =====
-- ctx: entries (the history, newest first), since (encounters since the
-- last shiny), total, shinies, enc / sh (species met / shiny), rec, here
-- ({species = %} where the bot is, or nil), needed ({species, have, need}
-- or nil), name(species), now (os.time()).

-- (1) the likeliest next shiny where the bot is, and the needed ones here
function M.next_shiny(ctx)
    local here = ctx.here
    if type(here) ~= "table" then return nil end
    local best, bp = nil, 0
    for sp, p in pairs(here) do
        if p > bp or (p == bp and best and sp < best) then best, bp = sp, p end
    end
    if not best or bp <= 0 or bp >= 99 then return nil end      -- (one species only: nothing to say)
    local text = string.format("Here, the next shiny is most likely %s %s - %s of what we meet.",
        article(name_of(ctx, best)), name_of(ctx, best), pct(bp / 100))
    local need, needP, topNeeded = {}, 0, false
    for _, e in ipairs(ctx.needed or {}) do
        local p = here[e.species]
        if p and p > 0 and (e.have or 0) < (e.need or 0) then
            if e.species == best then topNeeded = true
            else need[#need + 1] = {sp = e.species, p = p}; needP = needP + p end
        end
    end
    if topNeeded then return (text:gsub("%.$", " - and one we still need!")) end
    if #need == 0 then return text end
    table.sort(need, function(a, b) if a.p ~= b.p then return a.p > b.p end return a.sp < b.sp end)
    if #need == 1 then
        return string.format("%s The %s we still need is 1 in %s.", text, name_of(ctx, need[1].sp), one_in(needP / 100))
    end
    local names = {}
    for i = 1, math.min(3, #need) do names[i] = name_of(ctx, need[i].sp) end
    if #need > 3 then names[#names + 1] = "..." end
    return string.format("%s One we still need (%s) is 1 in %s.", text, table.concat(names, ", "), one_in(needP / 100))
end

-- (2) the run going on, and the last shiny of another species
function M.last_other(ctx)
    local E = ctx.entries or {}
    if not (E[1] and E[1].species) then return nil end
    local sp, n, enc = E[1].species, 0, tonumber(ctx.since) or 0
    while E[n + 1] and E[n + 1].species == sp do
        n = n + 1
        enc = enc + (tonumber(E[n].encounters) or 0)
    end
    local other = E[n + 1]
    if n < 2 or not other then return nil end
    local nm = name_of(ctx, sp)
    return string.format("The last %d shinies were %s %s. The last other one, %s %s, was %s encounters (%s) ago.",
        n, n == 2 and "both" or "all", nm, article(name_of(ctx, other.species)), name_of(ctx, other.species),
        commas(enc), ago((ctx.now or os.time()) - (other.time or 0)))
end

-- (binomial: k or more / k or fewer of n at p - its terms as logs, so
-- years of shinies don't run (1-p)^n down to 0)
local function binom_tail(k, n, p, upper)
    if p <= 0 then return upper and (k <= 0 and 1 or 0) or 1 end
    if p >= 1 then return upper and 1 or (k >= n and 1 or 0) end
    local lt, sum = n * math.log(1 - p), 0
    local step = math.log(p / (1 - p))
    for i = 0, n do
        if i > 0 then lt = lt + math.log((n - i + 1) / i) + step end
        if (upper and i >= k) or (not upper and i <= k) then sum = sum + math.exp(lt) end
    end
    return math.min(1, sum)
end
-- (3) the species with the most shinies: its share of them against its
-- share of what's met
function M.shiny_share(ctx)
    local shinies, total = tonumber(ctx.shinies) or 0, tonumber(ctx.total) or 0
    if shinies < 5 or total < M.ODDS then return nil end
    local best, n = nil, 0
    for sp, c in pairs(ctx.sh or {}) do
        c = tonumber(c) or 0
        if c > n or (c == n and best and sp < best) then best, n = sp, c end
    end
    local met = tonumber((ctx.enc or {})[best])
    if not best or n < 3 or not met or met <= 0 then return nil end
    local s = met / total
    local head = string.format("%s has given %d of %d shinies (%s) and is %s of all encounters", name_of(ctx, best), n, shinies,
        pct(n / shinies), pct(s))
    local more = n > shinies * s
    local p = binom_tail(n, shinies, s, more)
    if p > 0.25 then return head .. " - right on the odds." end
    return string.format("%s - %s than its share: only %s of runs get this %s.", head, more and "more" or "fewer",
        pct(p), more and "many" or "few")
end

-- (4) the fastest shiny: the history's, or the one kept from before it
function M.fastest(ctx)
    local rec, n, sp, t = ctx.rec or {}, nil, nil, nil
    for _, e in ipairs(ctx.entries or {}) do
        local c = tonumber(e.encounters) or 0
        if c >= 1 and e.species and (not n or c <= n) then n, sp, t = c, e.species, e.time end
    end
    local kn, ksp, kt = tostring(rec.shinyFast or ""):match("^(%d+)|(%d+)|(%d+)$")
    kn, ksp, kt = tonumber(kn), tonumber(ksp), tonumber(kt)
    if kn and (not n or kn < n or (kn == n and kt < t)) then n, sp, t = kn, ksp, kt end
    if not n then return nil end
    rec.shinyFast = string.format("%d|%d|%d", n, sp, t)
    local nm = name_of(ctx, sp)
    return string.format("The fastest shiny of the run: %s %s, only %s encounter%s after the one before, on %s - 1 in %s.",
        article(nm), nm, commas(n), n == 1 and "" or "s", date_text(t), one_in(1 - dry(n)))
end

-- (5) the wait for a shiny on average
function M.avg_wait(ctx)
    local shinies, total = tonumber(ctx.shinies) or 0, tonumber(ctx.total) or 0
    if shinies < 3 or total <= 0 then return nil end
    return string.format("%d shinies so far, one every %s encounters on average - the odds say %s.", shinies,
        commas(total / shinies), commas(M.ODDS))
end

-- (6) the most shinies in a day (the clock's days)
function M.best_day(ctx)
    local rec, days = ctx.rec or {}, {}
    for _, e in ipairs(ctx.entries or {}) do
        if e.time then local d = os.date("%Y-%m-%d", e.time); days[d] = (days[d] or 0) + 1 end
    end
    local n, day = 0, nil
    for d, c in pairs(days) do if c > n or (c == n and d < day) then n, day = c, d end end
    local kn, kd = tostring(rec.shinyBestDay or ""):match("^(%d+)|(%d+%-%d+%-%d+)$")
    kn = tonumber(kn)
    if kn and (kn > n or (kn == n and kd < day)) then n, day = kn, kd end
    if n < 2 then return nil end
    rec.shinyBestDay = n .. "|" .. day
    local y, m, d = day:match("^(%d+)-(%d+)-(%d+)$")
    return string.format("The best shiny day so far: %d shinies on %s.", n,
        date_text(os.time({year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12})))
end

-- (7) the quick ones and the slow ones, against the odds
function M.fast_slow(ctx)
    local all, fast, slow = 0, 0, 0
    for _, e in ipairs(ctx.entries or {}) do
        local c = tonumber(e.encounters) or 0
        if c >= 1 then
            all = all + 1
            if c < M.FAST_UNDER then fast = fast + 1 end
            if c > M.SLOW_OVER then slow = slow + 1 end
        end
    end
    if all < 10 then return nil end
    local ef, es = all * (1 - dry(M.FAST_UNDER - 1)), all * dry(M.SLOW_OVER)
    return string.format("%d of %d shinies came in under %s encounters and %d took over %s - the odds say about %s and %s.",
        fast, all, commas(M.FAST_UNDER), slow, commas(M.SLOW_OVER), commas(ef), commas(es))
end

-- (8) the longest run of one species - from M.LONG_RUN on (2 happens all the time)
function M.longest_run(ctx)
    local rec = ctx.rec or {}
    M.seed(rec, ctx.entries)
    local n, sp = tonumber(rec.shinyRunMax) or 0, tonumber(rec.shinyRunMaxSp)
    if n < M.LONG_RUN or not sp then return nil end
    if sp == 201 then return nil end
    local lsp, ln = M.leading(ctx.entries)
    local going = lsp == sp and ln == n
    return string.format("The longest run of one species: %d shinies in a row, all %s%s.", n, name_of(ctx, sp),
        going and " - and it's still going" or "")
end

return M
