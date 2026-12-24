-- launcher.lua (dev) - the playthrough bot's window. The ONLY script you
-- load into BizHawk's Lua Console: Open ROM, the settings, Start, Stop.
-- The bot decides what to do by itself (modules/play.lua: the story,
-- battles, healing, shopping, catching, the team, training) - there's no
-- module to pick any more. The old hunting launcher (module select, static
-- and egg targets, savestate slot) is kept as launcher_hunting.lua.
--
-- BizHawk doesn't allow emu.frameadvance() inside a UI callback, so the
-- buttons only set flags; the bot runs from the main loop at the bottom.
-- Stop is checked between moves (a battle under way is finished first).
--
-- Settings live in modules/data/gui_settings.txt as "play_<name>" (the
-- same file as the theme), saved on Save and on Start.
--
-- The stream overlay (overlay/scene.html): its relay (overlay/
-- overlay_relay.ps1, port 5012 - its own) is started here, hidden,
-- closing itself with BizHawk; data/overlay_feed.lua is ticked every frame
-- (it posts what changed, at most every few seconds) and gets the bot's
-- checkpoint (goal), training target (next), each wild encounter, and the
-- lines that matter (a checkpoint done, a shiny, a catch, a loss, the end).

local script_path = debug.getinfo(1, "S").source:sub(2)
local script_dir = script_path:match("(.*[/\\])") or "./"
package.path = script_dir .. "modules/?.lua;" .. script_dir .. "?.lua;" .. script_dir .. "?/init.lua;" .. package.path

-- BizHawk keeps loaded modules AND globals between the scripts of one
-- session: after the live bot's launcher ran (BizHawk starts it), require()
-- would hand this one the LIVE bot's modules - its stats (the lifetime
-- totals, which this run's encounters would then be added to), its shiny
-- history, its settings. So: every module this folder has is loaded fresh,
-- and the globals the bots share are dropped. (LAUNCHER_TEST_KEEP: the
-- offline test's stand-ins.)
do
    local keep = LAUNCHER_TEST_KEEP or {}
    local root = script_dir:gsub("\\", "/"):lower()
    for name in pairs(package.loaded) do
        if not keep[name] then
            local path = package.searchpath(name, package.path)
            if path and path:gsub("\\", "/"):lower():sub(1, #root) == root then package.loaded[name] = nil end
        end
    end
    for _, g in ipairs({"Gui", "GuiSettings", "Stats", "StatsWindow", "LiveView", "OverlayFeed", "PokemonNames", "ItemNames",
        "AutocrystalCurrentLocation"}) do
        if not keep[g] then _G[g] = nil end
    end
end

-- The never-stuck guard's frame wrapper (data/guard.lua) left on by a run
-- stopped mid-way - BizHawk keeps the globals: unwound before anything else
-- (the profiler below would take it for the real frame advance), or its old
-- clock would raise STALL out of this script's own idle loop; review,
-- 2026-11-16.
do
    local W = _G.AutocrystalGuardWrappers
    if W then
        local cur = emu.frameadvance
        while W[cur] do cur = W[cur] end
        emu.frameadvance = cur
        if AutocrystalOrigFrameadvance and W[AutocrystalOrigFrameadvance] then
            local o = AutocrystalOrigFrameadvance
            while W[o] do o = W[o] end
            AutocrystalOrigFrameadvance = o
        end
    end
end

-- Started before
-- anything else loads, so every ROM hook and frame is counted.
AutocrystalProfiler = nil
do
    local f = io.open(script_dir .. "profile_on.txt", "r")
    if f then
        f:close()
        local okP, P = pcall(require, "data.profiler")
        if okP and P then AutocrystalProfiler = P; pcall(P.start, script_dir .. "logs/profile.txt") end
    else
        if AutocrystalOrigFrameadvance then
            pcall(function() emu.frameadvance = AutocrystalOrigFrameadvance end)
            pcall(debug.sethook)
        end
        local okP, P = pcall(require, "data.profiler")
        if okP and P then pcall(P.watch, script_dir .. "logs/profile.txt") end
    end
end

Gui = require("gui_module")              -- (styling; sets the GuiSettings global)
GuiSettings.load()
Gui.apply_theme(GuiSettings.get_bool("darkmode") == true)
package.loaded["play"] = nil
local Play = require("play")
local settings = Play.load_settings(GuiSettings)

-- ------------------------------------------------------------ the stream overlay
local Paths = require("data.paths")
pcall(Paths.ensure, Paths.LOG_DIR)
OverlayFeed = require("data.overlay_feed")
-- The overlay's totals (TOTAL ENCOUNTERS, shinies, since the last one, per
-- hour): data/stats.lua, kept in modules/data/wild_stats.txt. Every wild
-- encounter of the run counts (on_encounter below).
Stats = require("data.stats")
pcall(Stats.load)
local ShinySavestate = require("data.shiny_savestate")
PokemonNames = PokemonNames or require("data.pokemon_names")
-- The Discord shiny / perfect DV channel (data/discord_shiny.lua): its
-- relay (discord_relay.ps1 - its own, port 5020; the user
-- bot's is on 5000). It reads the webhook from the settings file
-- (play_discord_shiny) for every message.
local DiscordShiny = require("data.discord_shiny")
local DiscordDaily = require("data.discord_daily")
local ShinyFacts = require("data.shiny_facts")    -- (runs of one species and the shiny history's facts)
-- The two relays: how each is started. Started now when one isn't
-- running as the version this launcher wants, and again whenever one dies,
-- hangs or is old (data/relay_watch.lua, below) - -Takeover stops an old
-- copy on its port first.
--   overlay: -MaintFile (the maintenance card stays on through a restart -
--     overlay/maint.js), -InboxFile (the bot's posts as lines in a file -
--     data/overlay.lua's M.INBOX, no web call the emulator waits on)
--   discord: -SpoolDir (the messages as files - data/discord_spool.lua)
local RelayWatch = require("data.relay_watch")
-- Files written many times a minute (the overlay's posts, the frame beat):
-- in RAM on Linux - /dev/shm - not on the disk. A post's write waited 70 ms
-- now and then when the disk was busy and held the game's frame.
-- Lua's own memory cleanup in tiny steps (Lua 5.4 incremental: a new cycle
-- right away, 1 KB steps) plus one small step at every frame's end (below):
-- the overlay's posts make lots of short-lived strings and tables, and the
-- collector cleaned them up in chunks of 40-70 ms inside a frame, 2026-12-19
-- (generational mode didn't help - its major cycles are one big chunk).
-- (12-23, timed on the VPS: at 100/200 every KB of new tables paid for 0.1 ms
-- of cleanup - 120 KB of planning or posting 10.3 ms, inside the frame. At
-- 150/12 it is 0.9 ms, and the memory in use grows by 2 MB.)
pcall(collectgarbage, "incremental", 150, 12, 10)
local function fast_path(name)
    if package.config:sub(1, 1) == "/" then return "/dev/shm/autocrystal-" .. name end
    return Paths.log_path(name)
end
local RELAY_VERSION = 2          -- (the relays' $RelayVersion)
local relays = {
    -- (overlay 3: the bot's posts can carry the chat vote's box - 2026-11-24)
    {name = "overlay", script = script_dir .. "overlay/overlay_relay.ps1", file = Paths.log_path("overlay_relay.alive"), version = 3,
     args = function() return string.format('-ExitWhenProcessGone EmuHawk -LogFile "%s" -ListenPort 5012 -MaintFile "%s" -InboxFile "%s"',
        Paths.log_path("overlay_relay_log.txt"), Paths.log_path("overlay_maint.json"), fast_path("overlay_inbox.jsonl")) end},
    {name = "discord", script = script_dir .. "discord_relay.ps1", file = Paths.log_path("discord_relay.alive"), version = RELAY_VERSION,
     skipInTests = true,
     args = function() return string.format('-ExitWhenProcessGone EmuHawk -LogFile "%s" -ListenPort %d -SpoolDir "%s"',
        Paths.log_path("discord_relay_log.txt"), DiscordShiny.PORT, Paths.log_path("")) end},
    -- YouTube chat's commands: chat/youtube_chat.js
    -- reads the stream's chat and writes the commands into a file the bot
    -- reads (data/chat.lua, below). Node - started without a window by
    -- chat/start_chat.ps1, watched like the relays. It idles until
    -- bot/youtube.txt has an API key. optional: no Node on this PC - three
    -- tries, then it's left alone (relays_heal).
    {name = "chat", script = script_dir .. "chat/start_chat.ps1", file = Paths.log_path("youtube_chat.alive"), version = 1,
     skipInTests = true, optional = true,
     args = function() return string.format('-ExitWhenProcessGone EmuHawk -LogFile "%s" -Out "%s" -Settings "%s" -State "%s" -Status "%s"',
        Paths.log_path("youtube_chat_log.txt"), Paths.log_path("chat_inbox.tsv"), script_dir .. "youtube.txt",
        Paths.log_path("youtube_chat_state.json"), Paths.log_path("youtube_chat_status.txt")) end},
}
local function relay_start(r)
    if r.skipInTests and LAUNCHER_TEST_KEEP then return end
    local f = io.open(r.script, "r")
    if not f then return end
    f:close()
    local cmd = string.format('start "" /min powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%s" %s -HeartbeatFile "%s" -Takeover',
        r.script, r.args(), r.file)
    -- Linux relays and their children (including Node) reset the inherited nice -15 to 0.
    if package.config:sub(1, 1) == "/" then
        cmd = string.format('setsid nohup taskset -c 0-5 nice -n 15 pwsh -NoProfile -File "%s" %s -HeartbeatFile "%s" -Takeover >/dev/null 2>&1 </dev/null &',
            r.script, r.args(), r.file)
    end
    pcall(os.execute, cmd)
    r.startedAt = os.time()
end
local function read_file(p)
    local f = io.open(p, "rb")
    if not f then return nil end
    local t = f:read("a")
    f:close()
    return t
end
-- (now: the ones not running as wanted - a healthy one of this version is left alone)
for _, r in ipairs(relays) do
    if LAUNCHER_TEST_KEEP or RelayWatch.why(os.time(), r, read_file) then relay_start(r) end
end

local W = 560
local IS_LINUX = package.config:sub(1, 1) == "/"
local form = forms.newform(W, 700, "autocrystal - Play")
forms.setlocation(form, 100, 100)
Gui.style_window(form)

local running = false
local startRequested, stopRequested, saveRequested, goalsRequested = false, false, false, false
local discordTestRequested = false
local dailyTestRequested = false
local Alerts = require("data.alerts")

-- ------------------------------------------------------------ top: buttons, status
local y = 12
Gui.style_header(forms.label(form, "Pokemon Crystal - the bot plays it by itself", 14, y, 400, 18))
y = y + 26

local function rom_loaded()
    local ok, system = pcall(emu.getsystemid)
    return ok and system ~= nil and system ~= "NULL"
end

local statusLabel, progressLabel
local ROM_FILTER = "Game Boy ROMs (*.gbc;*.gb)|*.gbc;*.gb|All Files (*.*)|*.*"
-- (loaded right in the click, like the old launcher: client.openrom() is
-- fine from a form callback, and BizHawk keeps this script running then)
local function on_open_rom()
    if running then return end
    local okPick, path = pcall(forms.openfile, "", GuiSettings.get_text("romdir") or "", ROM_FILTER)
    if not okPick or type(path) ~= "string" or path == "" then return end
    local ok, err = pcall(client.openrom, path)
    if ok and rom_loaded() then
        forms.settext(statusLabel, "Loaded. Check the settings, then Start.")
        local dir = path:match("^(.*)[/\\]")
        if dir then GuiSettings.set("romdir", dir); GuiSettings.save() end
    else
        forms.settext(statusLabel, "Couldn't open that ROM.")
        print("Open ROM: " .. tostring(err))
    end
end

local btnOpenRom = forms.button(form, "Open ROM", on_open_rom, 14, y, 96, 25)
local btnStart = forms.button(form, "Start", function() startRequested = true end, 114, y, 96, 25)
local btnStop = forms.button(form, "Stop", function() stopRequested = true end, 214, y, 96, 25)
local btnGoals = forms.button(form, "Show goals", function() goalsRequested = true end, 314, y, 96, 25)
for _, b in ipairs({btnOpenRom, btnStart, btnStop, btnGoals}) do Gui.style_button(b) end
forms.setproperty(btnStop, "Enabled", false)
y = y + 34
statusLabel = forms.label(form, rom_loaded() and "Ready. Check the settings, then Start." or "Open a ROM (Pokemon Crystal), then Start.", 14, y, W - 40, 18)
y = y + 20
progressLabel = forms.label(form, "", 14, y, W - 40, 18)
-- BizHawk lets Lua use HTTP only when it was started with --url_post /
-- --url_get (start_dev.bat passes them): without them nothing reaches the
-- overlay - say so right away instead of failing quietly.
do
    local okHttp, reply = pcall(comm.httpGet, "http://127.0.0.1:5012/messages?since=999999999")
    if not okHttp or reply == nil then
        forms.settext(progressLabel, "Overlay OFF: start BizHawk with start_dev.bat (it needs --url_post/--url_get).")
    end
end
y = y + 30

-- ------------------------------------------------------------ the settings
local SECTIONS = {mode = "The run", lowHp = "Healing", shop = "Shopping", catch = "Catching", trainMargin = "Training"}
local controls = {}     -- key -> {field, handle}
local LABEL_W, CTRL_X = 330, 360
for _, f in ipairs(Play.FIELDS) do
    if SECTIONS[f.key] then
        y = y + 6
        Gui.style_header(forms.label(form, SECTIONS[f.key], 14, y, 300, 18))
        y = y + 22
    end
    local v = settings[f.key]
    if f.kind == "check" then
        local h = forms.checkbox(form, f.label, 24, y)
        forms.setproperty(h, "Width", W - 60)
        pcall(forms.setproperty, h, "Checked", v == true)
        controls[f.key] = {field = f, handle = h}
        y = y + 26
    elseif f.kind == "choice" then
        forms.label(form, f.label, 24, y + 3, 110, 18)
        local items, current = {}, nil
        for _, c in ipairs(f.choices) do items[#items + 1] = c[2]; if c[1] == v then current = c[2] end end
        local h = forms.dropdown(form, items, 140, y, W - 180, 20)
        Gui.style_dropdown(h)
        -- (forms.dropdown sorts its items: pick ours by its text)
        if current then pcall(forms.settext, h, current) end
        controls[f.key] = {field = f, handle = h}
        y = y + 28
    else
        forms.label(form, f.label, 24, y + 3, LABEL_W, 18)
        local h = forms.textbox(form, tostring(v), 80, 20, "UNSIGNED", CTRL_X, y)
        Gui.style_textbox(h)
        controls[f.key] = {field = f, handle = h}
        y = y + 26
    end
end

-- Discord: the shiny / perfect DV channel's webhook (shown as stars -
-- anyone who sees it can post to the channel) and who to ping. Saved with
-- the settings, in gui_settings.txt (play_discord_shiny, play_discord_ping);
-- the relay re-reads the webhook for every message. Empty = no messages.
y = y + 6
Gui.style_header(forms.label(form, "Discord - shiny / perfect DV channel", 14, y, 300, 18))
y = y + 22
forms.label(form, "Webhook", 24, y + 3, 110, 18)
local txtDiscordHook = forms.textbox(form, GuiSettings.get_text("play_discord_shiny") or "", W - 180, 20, nil, 140, y)
Gui.style_textbox(txtDiscordHook)
pcall(forms.setproperty, txtDiscordHook, "PasswordChar", "*")
y = y + 26
forms.label(form, "Ping (user ID, or & + role ID)", 24, y + 3, 200, 18)
local txtDiscordPing = forms.textbox(form, GuiSettings.get_text("play_discord_ping") or "", 190, 20, nil, 230, y)
Gui.style_textbox(txtDiscordPing)
local btnDiscordTest = forms.button(form, "Send test", function() discordTestRequested = true end, W - 120, y - 2, 90, 24)
Gui.style_button(btnDiscordTest)
y = y + 30
forms.label(form, "Daily log webhook", 24, y + 3, 115, 18)
local txtDailyHook = forms.textbox(form, GuiSettings.get_text("play_discord_daily") or "", W - 290, 20, nil, 140, y)
Gui.style_textbox(txtDailyHook)
pcall(forms.setproperty, txtDailyHook, "PasswordChar", "*")
local btnDailyTest = forms.button(form, "Send daily test", function() dailyTestRequested = true end, W - 140, y - 2, 110, 24)
Gui.style_button(btnDailyTest)
y = y + 30
-- (the alerts channel - data/alerts.lua: red when the bot stops, yellow when it
-- fixed something itself. Saved as play_discord_alerts.)
forms.label(form, "Alerts webhook", 24, y + 3, 115, 18)
local txtAlertsHook = forms.textbox(form, GuiSettings.get_text("play_discord_alerts") or "", W - 180, 20, nil, 140, y)
Gui.style_textbox(txtAlertsHook)
pcall(forms.setproperty, txtAlertsHook, "PasswordChar", "*")
y = y + 30
-- (the same check as the user bot's Discord popup: a real Discord webhook only)
local function is_discord_webhook(url)
    local host = url:match("^https://([^/]+)/api/webhooks/%d+/[%w_%-]+$")
    host = host and host:lower()
    return host == "discord.com" or host == "discordapp.com" or host == "ptb.discord.com" or host == "canary.discord.com"
        or host == "ptb.discordapp.com" or host == "canary.discordapp.com"
end
-- Saves the two fields: nil, or what's wrong.
local function save_discord()
    local hook = (forms.gettext(txtDiscordHook) or ""):match("^%s*(.-)%s*$")
    local ping = (forms.gettext(txtDiscordPing) or ""):match("^%s*(.-)%s*$")
    local daily = (forms.gettext(txtDailyHook) or ""):match("^%s*(.-)%s*$")
    local alerts = (forms.gettext(txtAlertsHook) or ""):match("^%s*(.-)%s*$")
    if alerts ~= "" and not is_discord_webhook(alerts) then return "Alerts: that's not a webhook URL (https://discord.com/api/webhooks/...)." end
    if hook ~= "" and not is_discord_webhook(hook) then return "Discord: that's not a webhook URL (https://discord.com/api/webhooks/...)." end
    if daily ~= "" and not is_discord_webhook(daily) then return "Daily log: that's not a webhook URL (https://discord.com/api/webhooks/...)." end
    if ping ~= "" and not DiscordShiny.mention(ping) then return "Discord ping: a user ID (digits), or & and a role ID." end
    local changed = GuiSettings.set("play_discord_shiny", hook)
    changed = GuiSettings.set("play_discord_ping", ping) or changed
    changed = GuiSettings.set("play_discord_daily", daily) or changed
    changed = GuiSettings.set("play_discord_alerts", alerts) or changed
    if changed then GuiSettings.save() end
    return nil
end

-- The stream's maintenance card (overlay/maint.js - the whole stream, the
-- Pokegear's clock card: "Paused at 9:28 PM, back to hunting shortly. Why:
-- <the box>."): on and off by hand. The bot turns it
-- on itself when it stops on its own, and off when it starts (gone at once).
-- Works while the bot runs too; the relay keeps it through a restart.
y = y + 6
Gui.style_header(forms.label(form, "Stream - maintenance card", 14, y, 300, 18))
y = y + 22
forms.label(form, "Why", 24, y + 3, 110, 18)
local txtMaintWhy = forms.textbox(form, "a quick hotfix", 250, 20, nil, 140, y)
Gui.style_textbox(txtMaintWhy)
local maintOn = false
local btnMaint, maintLabel
local function show_maint(on, note)
    maintOn = on
    pcall(forms.settext, btnMaint, on and "Maintenance off" or "Maintenance on")
    pcall(forms.settext, maintLabel, note or (on and ("On since " .. os.date("%H:%M") .. ".") or "Off."))
end
-- why: on with that reason; nil: off. Says on the label if the relay didn't
-- take it (quiet: not when nothing was on anyway - every Start sends an off).
local function set_maint(why, quiet)
    local okP, posted = pcall(require("data.overlay").maint, why)
    if okP and posted then show_maint(why ~= nil)
    elseif not (quiet and not maintOn) then
        pcall(forms.settext, maintLabel, "The overlay relay didn't answer (start BizHawk with start_dev.bat).")
    end
end
btnMaint = forms.button(form, "Maintenance on", function()
    if maintOn then set_maint(nil); return end
    local why = (forms.gettext(txtMaintWhy) or ""):match("^%s*(.-)%s*$")
    set_maint(why ~= "" and why or "a quick hotfix")
end, W - 150, y - 2, 120, 24)
Gui.style_button(btnMaint)
y = y + 28
maintLabel = forms.label(form, "", 24, y, W - 60, 18)
-- (on already - left on before a restart: the button says so)
do
    local okHttp, reply = pcall(comm.httpGet, "http://127.0.0.1:5012/messages?since=999999999")
    if okHttp and type(reply) == "string" and reply:find('"maint"%s*:%s*{') then
        show_maint(true, "On (left on from before).")
    else
        show_maint(false)
    end
end
y = y + 22

y = y + 8
local saveLabel
local btnSave = forms.button(form, "Save settings", function() saveRequested = true end, 14, y, 120, 25)
Gui.style_button(btnSave)
local function set_controls(s)
    for key, c in pairs(controls) do
        local f, v = c.field, s[key]
        if f.kind == "check" then pcall(forms.setproperty, c.handle, "Checked", v == true)
        elseif f.kind == "choice" then
            for _, ch in ipairs(f.choices) do if ch[1] == v then pcall(forms.settext, c.handle, ch[2]) end end
        else forms.settext(c.handle, tostring(v)) end
    end
end
local btnDefaults = forms.button(form, "Defaults", function()
    set_controls(Play.defaults())
    forms.settext(saveLabel, "Defaults put back - Save to keep them.")
end, 140, y, 96, 25)
Gui.style_button(btnDefaults)
saveLabel = forms.label(form, "", 246, y + 5, W - 270, 18)
y = y + 40
forms.setsize(form, W, y + 40)

-- The settings as the controls have them: (table) or (nil, what's wrong).
local function read_controls()
    local s = {}
    for _, f in ipairs(Play.FIELDS) do
        local c = controls[f.key]
        local raw
        if f.kind == "check" then raw = forms.ischecked(c.handle) else raw = forms.gettext(c.handle) end
        local v, why = Play.check(f, raw)
        if v == nil then return nil, why end
        s[f.key] = v
    end
    return s
end

local function set_running(on)
    running = on
    forms.setproperty(btnStart, "Enabled", not on)
    forms.setproperty(btnOpenRom, "Enabled", not on)
    forms.setproperty(btnSave, "Enabled", not on)
    forms.setproperty(btnDefaults, "Enabled", not on)
    forms.setproperty(btnGoals, "Enabled", not on)
    forms.setproperty(btnDiscordTest, "Enabled", not on)
    pcall(forms.setproperty, txtDiscordHook, "Enabled", not on)
    pcall(forms.setproperty, txtDiscordPing, "Enabled", not on)
    pcall(forms.setproperty, btnDailyTest, "Enabled", not on)
    pcall(forms.setproperty, txtDailyHook, "Enabled", not on)
    if on then dailyTestRequested = false end      -- (a click with Start: never posts later)
    forms.setproperty(btnStop, "Enabled", on)
    for _, c in pairs(controls) do pcall(forms.setproperty, c.handle, "Enabled", not on) end
end

-- Each log line: the last one in the status line; the checkpoint and the
-- training target in the progress line; the overlay's goal/next and, for
-- what matters, its chat.
local function clip(text) return #text > 90 and (text:sub(1, 87) .. "...") or text end
-- The overlay's chat narrates what the bot does - every line, except the
-- ones that come with each battle or wild encounter (they'd flood it: the
-- encounter list shows those) and the bracketed notes to myself.
local OVERLAY_SKIP = {"^%(", " uses ", "^Ran from a wild", "^Won the wild", " vs .-%(Lv %d+%)%.$", "^Switch%-training", " on alone %(about ",
    "^Sending out", "^Not fighting the wild",
    "^A SHINY .- %(Lv %d+%)! Catching it%.$", "^Walker build", "^Have: ", "^Training target",
    "^Now on ", "^Walking to ", "^Rolled where to hunt",
    "^Hunting on .- for %d+ more ", "^Hunting on .- %- staying here", "^Won the trainer battle",
    "^Healed at the counter", "^Running: ", "^Catcher .- %(Lv %d+%): ", "^Hunt plan %- ",
    "^%d+ encounters so far", "^Switching to ", "^%d+ of %d+ forms; to catch", "^To catch shiny: ",
    "^%$%d+ is under %$%d+: rebattling Joey", "^%$%d+ and %d+ balls %- no more Joey rematches",
    "^Next rotation, at ",
    "^Story so far: ", "^[^:]+: %d+ of %d+ forms %(", "^To evolve: ",
    "^Soft reset %d+: ", "^%d+ soft resets for the ",
    "^Can't escape!", "^Daily backup of "}
-- The lines that say where things stand show on the stream only when it
-- changed - kept across restarts, so a restart says none of them again: where it hunts, the trapper leading
-- there (again at a new place), the phone plan, a number in the phone
-- (each once). modules/data/overlay_said.txt (LAUNCHER_SAID_FILE: tests).
-- (in a block: the main chunk is at Lua's 200 locals)
local fresh_on_stream
do
local SAID_FILE = LAUNCHER_SAID_FILE or (script_dir .. "modules/data/overlay_said.txt")
local SAID_KINDS = {{"place", "^Hunting on "}, {"trap", "^A target here can run away"}, {"phone", "^Phone plan: "}}
-- (no file yet - the start that brings this in: its first minutes' lines are
-- kept, not shown, so that start stays quiet too; LAUNCHER_SAID_SEED: tests)
local SAID_SEED = LAUNCHER_SAID_SEED or 300
local said, seedUntil = nil, nil
local function said_save()
    local f = io.open(SAID_FILE, "w")
    if not f then return end
    local keys = {}
    for k in pairs(said) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do f:write(k, "=", said[k], "\n") end
    f:close()
end
-- (false: it only says again what the stream knows)
function fresh_on_stream(text)
    if said == nil then
        said = {}
        local f = io.open(SAID_FILE, "r")
        if f then
            for line in f:lines() do local k, v = line:match("^([%w_]+)=(.*)$"); if k then said[k] = v end end
            f:close()
        elseif SAID_SEED > 0 then seedUntil = os.time() + SAID_SEED end
    end
    local quiet = seedUntil ~= nil and os.time() < seedUntil
    local who = text:match("^(.-)'s number is in the phone")
    if who then
        local k = "number_" .. who:gsub("%W", "")
        if said[k] then return false end
        said[k] = "1"
        said_save()
        return not quiet
    end
    for _, kd in ipairs(SAID_KINDS) do
        if text:match(kd[2]) then
            if said[kd[1]] == text then return false end
            said[kd[1]] = text
            if kd[1] == "place" then said.trap = nil end
            said_save()
            return not quiet
        end
    end
    return true
end
end
-- An encounter count worth a line.
local function count_milestone(n) return n == 5000 or n == 10000 or n == 50000 or (n >= 100000 and n % 100000 == 0) end
local function commas(n) local s = tostring(n); while true do local t, k = s:gsub("^(%d+)(%d%d%d)", "%1,%2"); s = t; if k == 0 then return s end end end
local function ordinal(n) local m = n % 100; local e = (m >= 11 and m <= 13) and "th" or ({"st", "nd", "rd"})[n % 10] or "th"; return commas(n) .. e end
-- Joey's rematches over every session (on_joey keeps them, in
-- play_joey_money.txt): the money, the wins, each win of the last 24 hours.
local joey = {money = 0, wins = nil, recent = {}, exp = 0}
local function joey_since(seconds)
    local sum, now = 0, os.time()
    for _, r in ipairs(joey.recent) do if now - r[1] < seconds then sum = sum + r[2] end end
    return sum
end
-- ...and some shorter there (the log file keeps them whole). Returns the
-- overlay's line, or nil: none.
local lastTeam = nil
local lastTraining = nil     -- (the last evolving / levelling line shown)
local function overlay_text(text)
    -- The ball reserve (play.lua's supply rule): the bot's own bookkeeping -
    -- it named the NEXT section's hardest catch, "a shiny Onix" before
    -- Falkner, every time the money changed. Only
    -- the walk to the Mart is news.
    if text:match("^%d+ balls? %- under the %d+ a shiny ") then
        if text:match(": to a Mart first") then return "Off to the Mart for more Poke Balls." end
        return nil
    end
    -- "Hunting on Route29 (day): 100% of encounters there are still needed -
    -- Sentret, Hoppip. (day-only: ...)" -> "Hunting on Route29 for Sentret, Hoppip."
    local place, rest = text:match("^Hunting on (.-) %(%a+%): %d+%% of encounters there are still needed %- (.*)$")
    if place then return "Hunting on " .. place .. "." end
    -- "Beat Joey again: +$64 ($2512 now; 48 rematches, $3072 this session)."
    -- -> his win count, then one of five, taking turns
    local won = tonumber(text:match("^Beat Joey again: %+%$(%d+)"))
    if won then
        local nth = joey.wins and (commas(joey.wins) .. " total wins, ") or ""
        local say = {
            function() return string.format("won $%s.", commas(won)) end,
            function() return string.format("$%s gained, $%s from Joey in total.", commas(won), commas(joey.money)) end,
            function() return string.format("$%s off Joey in the last 24 hours.", commas(joey_since(86400))) end,
            -- (a week at the pace of the wins kept - up to 24 hours of them,
            -- at least 12: fewer would guess wild; then the total instead)
            function()
                local span = joey.recent[1] and (os.time() - joey.recent[1][1]) or 0
                if span < 43200 then return string.format("$%s gained, $%s from Joey in total.", commas(won), commas(joey.money)) end
                local week = math.floor(joey_since(86400) / span * 7 * 86400 / 10 + 0.5) * 10
                return string.format("that evens out at around $%s a week from Joey.", commas(week))
            end,
            function() return string.format("$%s off Joey in the last hour.", commas(joey_since(3600))) end,
        }
        return "Beat Joey again - " .. nth .. say[((joey.wins or 0) % #say) + 1]()
    end
    -- A new move, in plain words:
    -- "Butterfree doesn't learn Safeguard (keeps its moves - best swap: for
    -- Poisonpowder, moves 63 -> 60: misc move)." -> "Butterfree skips
    -- Safeguard - Poisonpowder is more useful."
    local who, new, old = text:match("^(.-) learns (.-) in place of ([^%(%.]+)")
    if who then
        local why = text:match("%(moves %d+ %-> %d+: (.*)%)%.$") or ""
        local tail = why:find("its job") and "it needs it for its job" or "a stronger set"
        return string.format("%s learns %s and forgets %s - %s.", who, new, (old:gsub("%s+$", "")), tail)
    end
    local who2, new2 = text:match("^(.-) doesn't learn (.-) %(keeps its moves")
    if who2 then
        local keep = text:match("best swap: for (.-), moves")
        local why2 = text:match("moves %d+ %-> %d+: (.*)%)%.$") or text:match("keeps its moves: (.*)%)%.$") or ""
        local tail
        if why2:find("every move it knows is kept") then tail = "its moves are all needed for its job"
        elseif why2:find("sleep move is as good") then tail = "its sleep move is just as good"
        elseif keep then tail = keep .. " is more useful"
        else tail = "its moves are more useful" end
        return string.format("%s skips %s - %s.", who2, new2, tail)
    end
    -- "Joey wants a rematch - off to Route 30. (20 balls, $2448)"
    if text:match("Joey") then
        local short = text:gsub(" %(%d+ balls?, %$%d+%)$", "")
        return short
    end
    -- The team: when who's in it changes, not each level - who, by job,
    -- nothing more:
    -- "Team: catcher Butterfree, trapper Gastly." No levels, no whys in
    -- brackets or after a dash, no job that's "none yet".
    local rest = text:match("^Team: (.*)") or text:match("^Team as of now: (.*)")
    if rest or text:match("^Putting the hunting order back") then return nil end
    if rest then
        local parts = {}
        for part in (rest:gsub("%.$", "") .. " | "):gmatch("(.-) | ") do
            local job, who = part:match("^(.-): (.*)$")
            if job then
                who = who:gsub("%b()", ""):gsub(" at Lv %d+", ""):gsub(" Lv %d+", ""):gsub(" %- .*$", ""):gsub("  +", " "):gsub(" ,", ","):gsub("^ +", ""):gsub(" +$", "")
                if who ~= "" and not who:match("^none") then
                    parts[#parts + 1] = job:lower():gsub("^hm ", "HM ") .. " " .. who
                end
            end
        end
        if #parts == 0 then return nil end
        local short = "Team: " .. table.concat(parts, ", ") .. "."
        if short == lastTeam then return nil end
        lastTeam = short
        return short
    end
    -- "The story's done up to Falkner - now every shiny of Before Falkner."
    -- (the info bar's goal says the section) -> "Story done up to Falkner - now the shiny hunt."
    local upTo = text:match("^The story's done up to (.-) %- now every shiny of ")
    if upTo then
        local file = script_dir .. "modules/data/play_story_said.txt"
        local f = io.open(file, "r")
        local said = f and f:read("*l") or nil
        if f then f:close() end
        if said == upTo then return nil end
        f = io.open(file, "w")
        if f then f:write(upTo, "\n"); f:close() end
        return "Story done up to " .. upTo .. " - now the shiny hunt."
    end
    -- Evolving and levelling: the who and where, once - not the levels,
    -- the wild levels or the why at every level-up. The log file keeps the long line.
    local from, to, where = text:match("^Evolving (.-) %(Lv %d+%) into (.-) %(.-%): training it on (.-) %(wild")
    if from then
        local short = string.format("Training %s on %s to evolve it into %s.", from, where, to)
        if short == lastTraining then return nil end
        lastTraining = short
        return short
    end
    local who, on = text:match("^Levelling (.-) %(Lv .-%) on (.-) %(wild")
    if who then
        local short = string.format("Levelling %s on %s meanwhile.", who, on)
        if short == lastTraining then return nil end
        lastTraining = short
        return short
    end
    return text
end
-- The run's log file (1.2.0 keeps its logs too): every line the bot says,
-- with the time, in logs/play_<date>.txt - a new file each day. What the
-- Lua Console showed is still there after a crash or a restart.
local function log_line(text)
    local path = LAUNCHER_LOG_FILE or Paths.log_path("play_" .. os.date("%Y-%m-%d") .. ".txt")
    local f = io.open(path, "a")
    if f then f:write(os.date("%H:%M:%S "), text, "\n"); f:close() end
end
-- The Lua Console: BizHawk keeps every line in it and gets slower as it
-- grows (data/console_log.lua: users saw it at ~20,000 encounters). Every
-- print() is counted; past CONSOLE_CLEAR lines it's cleared - and each line
-- goes to the log file too, so nothing is lost. The real print is kept in a global, so loading the
-- launcher again can't wrap it twice.
CONSOLE_CLEAR = CONSOLE_CLEAR or 500
AutocrystalConsolePrint = AutocrystalConsolePrint or print
do
    local lines = 0
    print = function(...)
        local args = table.pack(...)
        local parts = {}
        for i = 1, args.n do parts[i] = tostring(args[i]) end
        local text = table.concat(parts, " ")
        local _, breaks = text:gsub("\n", "")
        lines = lines + 1 + breaks
        if lines > CONSOLE_CLEAR then
            lines = 1 + breaks
            pcall(console.clear)
        end
        AutocrystalConsolePrint(...)
        pcall(log_line, "(console) " .. text)
    end
end
-- A map's name the way people write it: "Route36" -> "Route 36",
-- "SproutTower2F" -> "Sprout Tower 2F", "Route31VioletGate" -> "Route 31
-- Violet Gate".
local function spaced_map(name)
    return (tostring(name):gsub("(%l)(%u)", "%1 %2"):gsub("(%a)(%d)", "%1 %2"):gsub("(%d)(%u%l)", "%1 %2"))
end
-- (alerts go into the log too; red ones ping the alerts role when one is set)
Alerts.log = function(t) pcall(log_line, t) end
Alerts.mention = DiscordShiny.mention(GuiSettings.get_text("play_discord_ping_alerts"))
local lastShown, lastShownAt = nil, 0
local function on_say(text)
    AutocrystalLastSay = text
    pcall(log_line, text)
    -- Viewer text can match status filters and even the STALL alert.
    if text:match(" is now .- %- named by .- %(1 of %d+ entries%)$") then
        pcall(OverlayFeed.say, text)
        return
    end
    pcall(Alerts.from_line, text)
    if not IS_LINUX then
        forms.settext(statusLabel, clip(text))
        if text:match("^Story %d+/%d+") or text:match("^Training target") or text:match("^Not done yet") then
            forms.settext(progressLabel, clip(text))
        end
    end
    local step = text:match("^Story %d+/%d+: (.-)%.?$")
    if step then pcall(OverlayFeed.set_goal, step) end
    local stepNo = text:match("^(Story %d+/%d+): ")
    if step and stepNo then pcall(OverlayFeed.set_next, stepNo .. ": " .. step) end
    local target = text:match("^Training target: (.-)%.?$")
    -- (without the margin: the game's font has no "+", and the level says it)
    if target then pcall(OverlayFeed.set_next, "Training: " .. (target:gsub(" %(top Pokemon Lv %d+%)", ""):gsub(" %+%d+$", ""))) end
    -- after the story: the section's hunt is the goal; where / what evolves is next
    local sect = text:match("^The story's done up to .- %- now every shiny of (.-)%.?$")
    if sect then pcall(OverlayFeed.set_goal, "Every shiny of " .. sect) end
    local evo = text:match("^Evolving (.-) %(Lv")
    local into = text:match(" into (.-) %(")
    if evo then pcall(OverlayFeed.set_next, "Evolving " .. evo .. (into and (" into " .. into) or "")) end
    for _, p in ipairs(OVERLAY_SKIP) do
        if text:match(p) then return end
    end
    local shown = overlay_text(text)
    if shown then
        local okF, fresh = pcall(fresh_on_stream, shown)
        if okF and fresh == false then return end
        -- (the same line again right after - "Down to 0 balls ... off to a
        -- Mart first" twice in one second, 2026-12-18: once)
        if shown == lastShown and os.time() - lastShownAt < 600 then return end
        lastShown, lastShownAt = shown, os.time()
        pcall(OverlayFeed.say, shown)
    end
end
-- Milestones worth a line on the stream: said once each, as they happen.
local function species_milestone(n) return n == 1000 or count_milestone(n) end
-- Now and then a fact about the run: once or twice
-- a day -
-- 8 to 16 hours apart, the time kept in the records file
-- so a restart doesn't bring one early (rec.factNext; LAUNCHER_FACT_FIRST: tests).
local FACT_MIN, FACT_MAX = 8 * 3600, 16 * 3600
-- Static and gift Pokemon (soft resets) rank only against each other, wild
-- ones only against wild ones. Set
-- below with the fact counts: wild_counts() / static_counts() -> {species =
-- count}, total.
local wild_counts, static_counts
local function fact_most()
    local enc, total = wild_counts()
    if total < 1000 then return nil end                -- (too few for a fact)
    local best, n = nil, 0
    for sp, c in pairs(enc) do
        if type(c) == "number" and (c > n or (c == n and best and sp < best)) then best, n = sp, c end
    end
    if not best then return nil end
    local name = (PokemonNames and PokemonNames[best]) or ("#" .. tostring(best))
    local s = tonumber((Stats.speciesShinies or {})[best]) or 0
    local shinyText = s == 0 and "none of them shiny yet" or string.format("%s of them shiny", commas(s))
    return string.format("%s is the most encountered wild species of the run - %s of all %s wild encounters, %.1f%%, %s.",
        name, commas(n), commas(total), 100 * n / total, shinyText)
end
-- (the same among the soft resets - only once two species have been reset for)
local function fact_most_static()
    local enc, total = static_counts()
    local best, n, kinds = nil, 0, 0
    for sp, c in pairs(enc) do
        kinds = kinds + 1
        if c > n or (c == n and best and sp < best) then best, n = sp, c end
    end
    if not best or kinds < 2 or total < 1000 then return nil end
    local name = (PokemonNames and PokemonNames[best]) or ("#" .. tostring(best))
    local s = tonumber((Stats.speciesShinies or {})[best]) or 0
    return string.format("%s has the most soft resets - %s of all %s, %.1f%%, %s.",
        name, commas(n), commas(total), 100 * n / total, s == 0 and "none of them shiny yet" or string.format("%s of them shiny", commas(s)))
end
-- The run's shiny luck: how many runs would do this badly - or
-- this well (Poisson, 1 in 8,192 each).
local function poisson_cdf(k, mean)
    local term, sum = math.exp(-mean), 0
    for i = 0, k do
        if i > 0 then term = term * mean / i end
        sum = sum + term
    end
    return sum
end
local function fact_luck()
    local total, s = Stats.totalEncounters or 0, Stats.totalShinies or 0
    if total < 8192 then return nil end                -- (not one shiny's worth yet)
    local e = total / 8192
    local head = s == 0 and string.format("No shiny yet in %s encounters - the odds say %.1f", commas(total), e)
        or string.format("%s shin%s in %s encounters - the odds say %.1f", commas(s), s == 1 and "y" or "ies", commas(total), e)
    local p = s < e and poisson_cdf(s, e) or (1 - poisson_cdf(s - 1, e))
    if p > 0.25 then return head .. ": about on the odds." end
    local how = (p < 0.05 and "" or "a bit ") .. (s < e and "unlucky" or "lucky")
    return string.format("%s: only %d%% of runs get %s - %s so far.", head, math.max(1, math.floor(p * 100 + 0.5)),
        s < e and "this few" or "this many", how)
end
-- DV records and the day's numbers, over every session
-- (modules/data/play_records.txt, key=value lines; LAUNCHER_RECORDS_FILE: tests).
local RECORDS_FILE = LAUNCHER_RECORDS_FILE or (script_dir .. "modules/data/play_records.txt")
local rec = {}
do
    local f = io.open(RECORDS_FILE, "r")
    if f then
        for line in f:lines() do local k, v = line:match("^(%w+)=(.*)$"); if k then rec[k] = v end end
        f:close()
    end
end
local function save_records()
    local f = io.open(RECORDS_FILE, "w")
    if not f then return end
    local keys = {}
    for k in pairs(rec) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do f:write(k, "=", tostring(rec[k]), "\n") end
    f:close()
end
-- (of the 65,536 DV sets, how many add up to s or more: SUM_AT_LEAST[s])
local SUM_AT_LEAST = {}
do
    local ways = {[0] = 1}
    for _ = 1, 4 do
        local nxt = {}
        for s, w in pairs(ways) do for d = 0, 15 do nxt[s + d] = (nxt[s + d] or 0) + w end end
        ways = nxt
    end
    local acc = 0
    for s = 60, 0, -1 do acc = acc + (ways[s] or 0); SUM_AT_LEAST[s] = acc end
    SUM_AT_LEAST[61] = 0
end
-- (a new record is said only this rare: 56+ or 4- of 60, about 1 in 936)
local RECORD_HIGH, RECORD_LOW = 56, 4
-- Anything rare, with its odds.
-- Gen 2: a wild one is shiny with Defense, Speed and Special DVs of 10 and
-- an Attack DV of 2, 3, 6, 7, 10, 11, 14 or 15 - 1 in 8,192.
local SHINY_ODDS = 8192
local SHINY_ATK = {[2] = true, [3] = true, [6] = true, [7] = true, [10] = true, [11] = true, [14] = true, [15] = true}
local STREAK_STEPS = {1000, 10000, 100000, 1000000}           -- a streak is said as its odds pass each
local DROUGHT_STEPS = {10, 100, 1000}                          -- no shiny for this long: 1 in 10, 100, 1000 hunts
local LUCK_ODDS = 20                                           -- a shiny this soon after the last: 1 in 20 or rarer
local SPECIES_DRY_PCT = {}                                    -- (was 20, 10, 5, 1, 0.1 %: one species never shiny, said as its chance passed each)
local ODDS_FROM = 5                                            -- a species this many times over its odds: said at each new whole number
local function shiny_milestone(n) return n == 5 or n == 10 or (n >= 20 and n % 10 == 0) end
local PIN_SHINY, PIN_DVS = 2, 1                                -- the overlay's pinned news (a shiny outranks DVs)
local streak = {species = nil, n = 0, odds = 1, said = 0}
local function one_in(p) return commas(math.floor(1 / p + 0.5)) end
-- (no shiny in n encounters: this likely)
local function dry(n) return (1 - 1 / SHINY_ODDS) ^ n end
-- (the % of this species where the bot is now, from the overlay's encounter table)
local function odds_here(species)
    local ok, p = pcall(OverlayFeed.odds_here, species)
    return ok and p or nil
end
local function sole_here(species)
    if species == 201 then return true end
    local p = odds_here(species)
    return p ~= nil and p >= 99
end
-- The day's rare moments for the #daily-log message: kept in the records file as rec.dayMoments -
-- "id|oneIn|event|detail" joined by ";" - the rarest DAY_MOMENTS_KEPT, the
-- rest only counted (rec.dayMomentsMore). An id seen again (a streak that
-- grows) updates its entry.
local DAY_MOMENTS_KEPT = 20
local function day_moments()
    local list = {}
    for item in tostring(rec.dayMoments or ""):gmatch("[^;]+") do
        local id, oneIn, ev, det = item:match("^([^|]*)|([^|]*)|([^|]*)|(.*)$")
        if id then list[#list + 1] = {id = id, oneIn = tonumber(oneIn) or 0, event = ev, detail = det} end
    end
    return list
end
local function day_moment(id, oneIn, event, detail)
    if not rec.day or not DiscordDaily.tier(oneIn) then return end
    local clean = function(s) return (tostring(s or ""):gsub("[|;\r\n]", " ")) end
    local list, found = day_moments(), false
    for _, m in ipairs(list) do
        if m.id == id then
            -- (its rarest: a streak's odds can drop back when a step's odds aren't known)
            if oneIn >= m.oneIn then m.oneIn, m.event, m.detail = oneIn, clean(event), clean(detail) end
            found = true
        end
    end
    if not found then
        -- (the streak cut last time, grown back in: it was counted in "+N more" - not twice)
        if clean(id) == rec.dayMomentsCut then
            rec.dayMomentsMore = math.max(0, (tonumber(rec.dayMomentsMore) or 0) - 1); rec.dayMomentsCut = ""
        end
        list[#list + 1] = {id = clean(id), oneIn = oneIn, event = clean(event), detail = clean(detail)}
    end
    table.sort(list, function(a, b) return a.oneIn > b.oneIn end)
    while #list > DAY_MOMENTS_KEPT do
        local cut = table.remove(list)
        rec.dayMomentsMore = (tonumber(rec.dayMomentsMore) or 0) + 1
        if cut.id:sub(1, 1) == "s" then rec.dayMomentsCut = cut.id end
    end
    local parts = {}
    for i, m in ipairs(list) do parts[i] = string.format("%s|%d|%s|%s", m.id, math.floor(m.oneIn + 0.5), m.event, m.detail) end
    rec.dayMoments = table.concat(parts, ";")
end
-- The day's "over its odds" steps for the #daily-log message: rec.dayOdds - "NAME|x|oneIn" joined by ";", one per species,
-- its highest step of the day.
local function day_odds()
    local list = {}
    for item in tostring(rec.dayOdds or ""):gmatch("[^;]+") do
        local nm, x, oneIn = item:match("^([^|]*)|(%d+)|(%d+)$")
        if nm then list[#list + 1] = {name = nm, x = tonumber(x), oneIn = tonumber(oneIn)} end
    end
    return list
end
local function day_odd(nm, x, oneIn)
    if not rec.day then return end
    nm = tostring(nm):gsub("[|;\r\n]", " ")
    local list, found = day_odds(), false
    for _, o in ipairs(list) do
        if o.name == nm then found = true; if x > o.x then o.x, o.oneIn = x, oneIn end end
    end
    if not found then list[#list + 1] = {name = nm, x = x, oneIn = oneIn} end
    local parts = {}
    for i, o in ipairs(list) do parts[i] = string.format("%s|%d|%d", o.name, o.x, math.floor(o.oneIn + 0.5)) end
    rec.dayOdds = table.concat(parts, ";")
end

local function day_count(key) rec[key] = (tonumber(rec[key]) or 0) + 1 end
-- (the day's best and worst DVs, by their sum)
local function day_dvs(name, sum)
    if not rec.day then return end
    if not tonumber(rec.dayBest) or sum > tonumber(rec.dayBest) then rec.dayBest, rec.dayBestName = sum, name end
    if not tonumber(rec.dayWorst) or sum < tonumber(rec.dayWorst) then rec.dayWorst, rec.dayWorstName = sum, name end
end
-- (the facts from here to FACTS in a block: the main chunk is near Lua's
-- 200 locals - the helpers stay in it, only these three come out)
local FACTS, fact_count, fc_save
do
-- More facts.
local function pct_text(p)
    p = p * 100
    return p >= 10 and string.format("%.0f%%", p) or p >= 0.1 and string.format("%.1f%%", p) or string.format("%.2f%%", p)
end
local function species_name(sp) return (PokemonNames and PokemonNames[sp]) or ("#" .. tostring(sp)) end
-- (the species with the most shinies - two or more, and alone at the top)
local function fact_most_shiny()
    local best, n, tie = nil, 0, false
    for sp, c in pairs(Stats.speciesShinies or {}) do
        if type(c) == "number" then
            if c > n then best, n, tie = sp, c, false elseif c == n then tie = true end
        end
    end
    if not best or n < 2 or tie then return nil end
    return string.format("%s has been shiny %d times - more than any other species.", species_name(best), n)
end
-- (the wait since the last shiny, against the odds)
local function fact_drought_now()
    local since = Stats.encountersSinceShiny or 0
    if since < SHINY_ODDS then return nil end
    return string.format("%s encounters since the last shiny - %s of hunts go this long.", commas(since), pct_text(dry(since)))
end
-- (the species met most that was never shiny)
local function fact_never_shiny()
    local best, n = nil, 0
    local sh = Stats.speciesShinies or {}
    for sp, c in pairs((wild_counts())) do
        if type(c) == "number" and (tonumber(sh[sp]) or 0) == 0 and c > n then best, n = sp, c end
    end
    if not best or n < SHINY_ODDS then return nil end
    return string.format("%s: %s met and never shiny - a %s chance to go this long.", species_name(best), commas(n), pct_text(dry(n)))
end
-- (the species met least)
local function fact_rarest()
    local enc, total = wild_counts()
    if total < 10000 then return nil end
    local best, n = nil, math.huge
    for sp, c in pairs(enc) do
        if type(c) == "number" and c > 0 and c < n then best, n = sp, c end
    end
    if not best then return nil end
    if n == 1 then
        return string.format("The rarest meeting of the run: %s, met just once in %s wild encounters.", species_name(best), commas(total))
    end
    return string.format("The rarest meeting of the run: %s, met only %s times in %s wild encounters - about 1 in %s.",
        species_name(best), commas(n), commas(total), commas(math.floor(total / n + 0.5)))
end
-- (perfect and 0/0/0/0 DVs met)
local function fact_perfect()
    local p, z = 0, 0
    for _, c in pairs(Stats.speciesPerfect or {}) do p = p + (tonumber(c) or 0) end
    for _, c in pairs(Stats.speciesPerfectNegative or {}) do z = z + (tonumber(c) or 0) end
    if p + z == 0 then return nil end
    local function cnt(n) return n == 0 and "none" or tostring(n) end
    return string.format("Perfect DVs (15/15/15/15) met so far: %s; all-zero DVs (0/0/0/0): %s - 1 in 65,536 each.", cnt(p), cnt(z))
end
-- (time on the clock and the pace)
local function fact_pace()
    local hours = (tonumber(OverlayFeed.runtime) or 0) / 3600
    local total = Stats.totalEncounters or 0
    if hours < 24 or total < 1000 then return nil end
    local avg = commas(math.floor(total / hours + 0.5))
    local t = os.date("*t")
    local h = (os.time() - os.time({year = t.year, month = t.month, day = t.day, hour = 0})) / 3600
    local n = tonumber(rec.dayTotal) and (total - tonumber(rec.dayTotal))
    if rec.day == os.date("%Y-%m-%d") and n and n > 0 and h >= 3 then
        return string.format("%s hours on the clock so far - about %s encounters an hour today, %s on average over the whole run.",
            commas(math.floor(hours)), commas(math.floor(n / h + 0.5)), avg)
    end
    return string.format("%s hours on the clock so far - about %s encounters an hour.", commas(math.floor(hours)), avg)
end
-- (the longest wait for a shiny - kept since 2026-11-23: rec.droughtMax)
local function fact_drought_record()
    local n = tonumber(rec.droughtMax) or 0
    if n < SHINY_ODDS then return nil end
    return string.format("The longest wait for a shiny so far: %s encounters - only %s of hunts go that long.", commas(n), pct_text(dry(n)))
end
-- (the day with the most encounters - kept since 2026-11-23: rec.busiest, rec.busiestDay)
local function fact_busiest()
    local n = tonumber(rec.busiest) or 0
    local y, m, d = tostring(rec.busiestDay or ""):match("^(%d+)-(%d+)-(%d+)$")
    if n == 0 or not y then return nil end
    local when = os.date("%A %B %d", os.time({year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12}))
    return string.format("The busiest day so far: %s, with %s encounters.", when, commas(n))
end
local function fact_berries()
    local n = tonumber(OverlayFeed.berries) or 0
    local y, m, d = tostring(rec.berriesFrom or ""):match("^(%d+)-(%d+)-(%d+)$")
    if n < 1 or not y then return nil end
    local days = (os.time() - os.time({year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 0})) / 86400
    if days < 2 then return nil end
    local per = n / days
    return string.format("%s berr%s picked so far - about %s a day.", commas(n), n == 1 and "y" or "ies",
        per >= 10 and string.format("%d", math.floor(per + 0.5)) or string.format("%.1f", per))
end
-- (the day this run began: counted for "about N berries a day")
if not rec.berriesFrom or rec.berriesFrom == "2026-11-22" then rec.berriesFrom = os.date("%Y-%m-%d") end
-- A one-time fix: on
-- 2026-11-15 17:50 a wild Ditto on Route 34 transformed into the catcher
-- Butterfree - a real shiny, its DVs copied - and the walker reported it
-- again as a new wild encounter: a shiny Butterfree, counted once in the
-- stats and the shiny history. Taken back out, once (rec.fixDittoBf); the
-- walker no longer reports a transformed one (data/walker.lua).
if rec.fixDittoBf ~= "1" then
    pcall(function()
        local BF, WHEN = 12, 1794761431
        local History = require("data.shiny_history")
        if not History.loaded then History.load() end
        local at = nil
        for i, e in ipairs(History.entries) do if e.time == WHEN and e.species == BF then at = i end end
        if at and (Stats.speciesEncounters[BF] or 0) >= 1 and (Stats.speciesShinies[BF] or 0) >= 1 then
            -- (the next shiny's wait counted from it: from the one before instead)
            local newer = History.entries[at - 1]
            if newer then newer.encounters = (newer.encounters or 0) + (History.entries[at].encounters or 0) end
            table.remove(History.entries, at)
            local hp = debug.getinfo(History.load, "S").source:sub(2):match("(.*[/\\])") .. "shiny_history.txt"
            local f = io.open(hp, "w")
            if f then
                for _, e in ipairs(History.entries) do
                    f:write(string.format("%d|%s|%d\n", e.time, e.species and tostring(e.species) or "", e.encounters or 0))
                end
                f:close()
            end
            History.load()
            local function dec(t) t[BF] = (t[BF] or 0) - 1; if t[BF] <= 0 then t[BF] = nil end end
            dec(Stats.speciesEncounters); dec(Stats.speciesShinies)
            Stats.totalEncounters = Stats.totalEncounters - 1
            Stats.totalShinies = Stats.totalShinies - 1
            Stats.save()
            print("Fixed the stats: the shiny Butterfree of 2026-11-15 was a transformed Ditto - taken out.")
        end
    end)
    rec.fixDittoBf = "1"
    save_records()
end

-- More facts again. The run's own numbers: the 2nd / 3rd
-- most met, one species' shiny luck, how many species. The rest needs
-- counting that Stats doesn't keep - by the game's time of day, today,
-- this week, by method, by the clock's hour, each species since its last
-- shiny and its DVs - kept in their own file from 2026-11-24 on
-- (modules/data/fact_counts.txt, saved every FC_SAVE_EVERY encounters;
-- LAUNCHER_FACTS_FILE: tests).
do
local FC_FILE = LAUNCHER_FACTS_FILE or (script_dir .. "modules/data/fact_counts.txt")
-- (50, not 500: a restart loses what's not saved - 4 restarts in 5 days
-- left Pidgey's count 400 short; the file is ~1.5 KB. 2026-12-12)
local FC_SAVE_EVERY = 50
-- (atShiny: each species' Stats count at its last shiny - its "since" is
-- Stats' count less that, so it can't drift)
-- (static: each species' soft-reset encounters, from 2026-12-17 on)
local FC_TABLES = {"tod_MORN", "tod_DAY", "tod_NITE", "day", "week", "m_fish", "m_tree", "m_walk", "hours", "hoursSeen", "since", "dvSum", "dvN", "atShiny", "static"}
local fc = {}
do
    for _, k in ipairs(FC_TABLES) do fc[k] = {} end
    local f = io.open(FC_FILE, "r")
    if f then
        for line in f:lines() do
            local k, v = line:match("^([%w_]+)=(.*)$")
            if k and fc[k] and type(fc[k]) == "table" then
                for a, b in v:gmatch("(%d+):(%d+)") do fc[k][tonumber(a)] = tonumber(b) end
            elseif k then fc[k] = v end
        end
        f:close()
    end
    fc.from = fc.from or os.date("%Y-%m-%d")
end
local fcUnsaved = 0
function fc_save()
    local f = io.open(FC_FILE, "w")
    if not f then return end
    local keys = {}
    for k in pairs(fc) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local v = fc[k]
        if type(v) == "table" then
            local parts = {}
            for a, b in pairs(v) do parts[#parts + 1] = a .. ":" .. math.floor(b) end
            table.sort(parts)
            f:write(k, "=", table.concat(parts, ","), "\n")
        else f:write(k, "=", tostring(v), "\n") end
    end
    f:close()
    fcUnsaved = 0
end
-- Once (2026-12-12): the count at the last shiny of each species whose
-- last shiny was after 2026-11-17 - from the play logs, which have every
-- encounter since then (each day's within 2 of its recap; Nov 13-16 miss
-- thousands). Stats' count then less the log's encounters after it, as of
-- 2026-12-12 22:56. Only while that's still the species' last shiny
-- ({count, its shinies}); the rest wait for their next shiny.
if rec.fixAtShiny ~= "1" then
    local AT = {[10] = {13315, 2}, [16] = {45323, 6}, [41] = {58172, 2}, [74] = {101469, 11}, [161] = {1242, 1}}
    for sp, v in pairs(AT) do
        if not fc.atShiny[sp] and (tonumber((Stats.speciesShinies or {})[sp]) or 0) == v[2] then fc.atShiny[sp] = v[1] end
    end
    fc_save()
    rec.fixAtShiny = "1"
    save_records()
end
-- The starters are only ever met by soft resets - all of their count is
-- static, kept level with Stats' at every start (a restart loses what the
-- counts file hasn't saved; before 2026-12-17 nothing was counted static).
do
    local changed = false
    for _, sp in ipairs({152, 155, 158}) do
        local n = tonumber((Stats.speciesEncounters or {})[sp]) or 0
        if n > (fc.static[sp] or 0) then fc.static[sp] = n; changed = true end
    end
    if changed then fc_save() end
end
-- (a species counts as static when most of its encounters were soft resets)
local function is_static(sp)
    local s = fc.static[sp]
    return s ~= nil and s * 2 >= (tonumber((Stats.speciesEncounters or {})[sp]) or 0)
end
wild_counts = function()
    local t, total = {}, 0
    for sp, c in pairs(Stats.speciesEncounters or {}) do
        local n = (tonumber(c) or 0) - (fc.static[sp] or 0)
        if n > 0 and not is_static(sp) then t[sp] = n; total = total + n end
    end
    return t, total
end
static_counts = function()
    local t, total = {}, 0
    for sp, n in pairs(fc.static) do
        if n > 0 and is_static(sp) then t[sp] = n; total = total + n end
    end
    return t, total
end
-- (the overlay's MOST MET card: the same two lists)
OverlayFeed.encounter_split = {wild = wild_counts, static = static_counts}
local function monday()
    local t = os.date("*t")
    return os.date("%Y-%m-%d", os.time() - ((t.wday + 5) % 7) * 86400)
end
-- (wBattleType D230, Crystal: 4 fishing, 8 a Headbutt tree, 0 a wild one
-- walked into; anything else - a gift, a soft reset - no method)
local METHODS = {[0] = "m_walk", [4] = "m_fish", [8] = "m_tree"}
local function is_crystal()
    local ok, v, reg = pcall(function() return memory.readbyte(0x141), memory.readbyte(0x142) end)
    return ok and v == 0x54 and reg ~= 0x4A and reg ~= 0x4B
end
local function bump(t, k, n) t[k] = (t[k] or 0) + (n or 1) end
-- (one encounter into the counts - milestones, for a species Stats counts)
function fact_count(species, atk, def, spe, spc, shiny)
    local today = os.date("%Y-%m-%d")
    if fc.dayDate ~= today then fc.day, fc.dayDate = {}, today end
    local wk = monday()
    if fc.weekStart ~= wk then fc.week, fc.weekStart = {}, wk end
    bump(fc.day, species); bump(fc.week, species)
    -- (saved at once: ~75 resets an hour, and a restart must not lose them)
    if AutocrystalSoftResetting then bump(fc.static, species); fcUnsaved = FC_SAVE_EVERY end
    if is_crystal() then
        local wram = require("data.frame_search").wram
        local okT, tod = pcall(wram, 0xD269)
        local name = okT and ({[0] = "tod_MORN", [1] = "tod_DAY", [2] = "tod_NITE"})[tod]
        if name then bump(fc[name], species) end
        local okB, bt = pcall(wram, 0xD230)
        local m = okB and METHODS[bt]
        if m then bump(fc[m], species) end
    end
    -- (the clock's hour, and how many of that hour the bot has run through)
    local h, hourKey = tonumber(os.date("%H")), os.date("%Y-%m-%d-%H")
    bump(fc.hours, h)
    if fc.lastHour ~= hourKey then fc.lastHour = hourKey; bump(fc.hoursSeen, h) end
    -- (since its last shiny: exact only for a species never shiny - its whole
    -- count - or one shiny again since counting began)
    if shiny then
        fc.since[species] = 0
        fc.atShiny[species] = tonumber((Stats.speciesEncounters or {})[species]) or 0
        fc_save()
    elseif fc.since[species] then bump(fc.since, species)
    elseif (tonumber((Stats.speciesShinies or {})[species]) or 0) == 0 then
        fc.since[species] = tonumber((Stats.speciesEncounters or {})[species]) or 1
    end
    bump(fc.dvSum, species, (atk or 0) + (def or 0) + (spe or 0) + (spc or 0)); bump(fc.dvN, species)
    fcUnsaved = fcUnsaved + 1
    if fcUnsaved >= FC_SAVE_EVERY then fc_save() end
end
-- (the most met of a count table, its count and the table's total - wild
-- species only)
local function top_of(t, rank)
    local list, total = {}, 0
    for sp, n in pairs(t or {}) do
        if not is_static(sp) then list[#list + 1] = {sp = sp, n = n}; total = total + n end
    end
    table.sort(list, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.sp < b.sp end)
    local e = list[rank or 1]
    if not e then return nil end
    return e.sp, e.n, total
end
local function shiny_part(sp)
    local s = tonumber((Stats.speciesShinies or {})[sp]) or 0
    return s == 0 and "none of them shiny yet" or string.format("%s of them shiny", commas(s))
end
-- (the 2nd and 3rd most met)
local function fact_rank(rank)
    return function()
        local enc, total = wild_counts()
        if total < 1000 then return nil end
        local sp, n = top_of(enc, rank)
        if not sp then return nil end
        return string.format("%s is the %s most encountered wild species - %s met (%.1f%%), %s.",
            species_name(sp), rank == 2 and "2nd" or "3rd", commas(n), 100 * n / total, shiny_part(sp))
    end
end
-- (one species' shiny luck: the one furthest from its odds, 2 shinies' worth met or more)
local function fact_species_luck()
    local best, bp
    for sp, n in pairs(Stats.speciesEncounters or {}) do
        if type(n) == "number" and n >= 2 * SHINY_ODDS then
            local s, e = tonumber((Stats.speciesShinies or {})[sp]) or 0, n / SHINY_ODDS
            local p = s < e and poisson_cdf(s, e) or (1 - poisson_cdf(s - 1, e))
            if not bp or p < bp then best, bp = sp, p end
        end
    end
    if not best then return nil end
    local n = Stats.speciesEncounters[best]
    local s, e = tonumber((Stats.speciesShinies or {})[best]) or 0, n / SHINY_ODDS
    local head = string.format("%s: %s met and %s shiny - the odds say %.1f", species_name(best), commas(n), s == 0 and "none" or commas(s), e)
    if bp > 0.25 then return head .. ", right on the odds." end
    return string.format("%s - only %d%% of hunts get %s.", head, math.max(1, math.floor(bp * 100 + 0.5)), s < e and "this few" or "this many")
end
-- (how many species met, how many of them shiny)
local function fact_variety()
    local met, sh = 0, 0
    for _, n in pairs(Stats.speciesEncounters or {}) do if (tonumber(n) or 0) > 0 then met = met + 1 end end
    for _, n in pairs(Stats.speciesShinies or {}) do if (tonumber(n) or 0) > 0 then sh = sh + 1 end end
    if met < 5 then return nil end
    return string.format("%d different species met so far, %s of them shiny.", met, sh == 0 and "none" or tostring(sh))
end
-- (a species met since its last shiny: from its count then, else the old
-- added-up one)
local function since_of(sp)
    local at = fc.atShiny[sp]
    if at then return math.max(0, (tonumber((Stats.speciesEncounters or {})[sp]) or 0) - at) end
    return fc.since[sp]
end
-- (the species longest since its last shiny - one that has been shiny)
local function fact_overdue()
    local best, n, seen = nil, 0, {}
    for sp in pairs(fc.atShiny) do seen[sp] = true end
    for sp in pairs(fc.since) do seen[sp] = true end
    for sp in pairs(seen) do
        local c = since_of(sp)
        if (tonumber((Stats.speciesShinies or {})[sp]) or 0) > 0 and c and c > n then best, n = sp, c end
    end
    if not best or n < SHINY_ODDS then return nil end
    return string.format("%s: %s met since its last shiny - %s of hunts go this long.", species_name(best), commas(n), pct_text(dry(n)))
end
-- (the most met by the game's time of day)
local function fact_tod(key, when, min)
    return function()
        local sp, n, total = top_of(fc[key])
        if not sp or total < (min or 1000) then return nil end
        return string.format("%s, %s is met most - %.0f%% of %s %s encounters.", when, species_name(sp), 100 * n / total, commas(total),
            key == "tod_MORN" and "morning" or key == "tod_DAY" and "daytime" or "night")
    end
end
local function fact_today()
    if fc.dayDate ~= os.date("%Y-%m-%d") then return nil end
    local sp, n, total = top_of(fc.day)
    if not sp or total < 1000 then return nil end
    return string.format("Today's most met: %s - %s of %s encounters (%.0f%%).", species_name(sp), commas(n), commas(total), 100 * n / total)
end
local function fact_week()
    if fc.weekStart ~= monday() then return nil end
    local sp, n, total = top_of(fc.week)
    if not sp or total < 5000 then return nil end
    return string.format("This week's most met: %s - %s of %s encounters (%.0f%%).", species_name(sp), commas(n), commas(total), 100 * n / total)
end
-- (the most met by fishing, Headbutt, or walking into one)
local function fact_method(key)
    return function()
        local sp, n, total = top_of(fc[key])
        if not sp or total < 1000 then return nil end
        local how = key == "m_fish" and "Fishing: %s bites most - %.0f%% of %s bites."
            or key == "m_tree" and "Headbutt: %s falls out of the trees most - %.0f%% of %s."
            or "In the grass, caves and water: %s is met most - %.0f%% of %s encounters."
        return string.format(how, species_name(sp), 100 * n / total, commas(total))
    end
end
-- (the clock's busiest hour, by encounters per hour run)
local function fact_busy_hour()
    local hours, best, bestAvg = 0, nil, 0
    for h, seen in pairs(fc.hoursSeen) do
        if seen >= 3 then
            hours = hours + 1
            local avg = (fc.hours[h] or 0) / seen
            if avg > bestAvg then best, bestAvg = h, avg end
        end
    end
    if hours < 12 or not best then return nil end
    return string.format("The busiest hour of the day: %02d:00-%02d:00, about %s encounters an hour.", best, (best + 1) % 24, commas(math.floor(bestAvg + 0.5)))
end
-- (the highest and lowest average DVs - their sum of 60, the odds say 30;
-- species with DV_AVG_MIN met or more)
local DV_AVG_MIN = 1000
local function fact_dv_avg(highest)
    return function()
        local best, avg, met, species = nil, nil, 0, 0
        for sp, n in pairs(fc.dvN) do
            if n >= DV_AVG_MIN then
                species = species + 1
                local a = (fc.dvSum[sp] or 0) / n
                if not avg or (highest and a > avg) or (not highest and a < avg) then best, avg, met = sp, a, n end
            end
        end
        -- (three to compare at least: with one, "highest" and "lowest" would
        -- name the same species)
        if not best or species < 3 then return nil end
        return string.format("The %s average DVs: %s, %.2f of 60 over %s met - the odds say 30.",
            highest and "highest" or "lowest", species_name(best), avg, commas(met))
    end
end
-- The shiny history's facts: the likeliest next shiny here,
-- the run going on and the last other species, one species' share of the
-- shinies, the fastest, the wait on average, the best day, the quick and
-- slow ones, the longest run (from 3).
local function sf_ctx()
    local H = require("data.shiny_history")
    if not H.loaded then H.load() end
    local okH, here = pcall(OverlayFeed.here_odds)
    return {entries = H.entries, since = Stats.encountersSinceShiny or 0, total = Stats.totalEncounters or 0,
        shinies = Stats.totalShinies or 0, enc = Stats.speciesEncounters or {}, sh = Stats.speciesShinies or {},
        rec = rec, here = okH and here or nil, needed = OverlayFeed.neededList, name = species_name, now = os.time()}
end
local function fact_sf(key) return function() return ShinyFacts[key](sf_ctx()) end end
-- (the order they take turns in: the most-met kinds spread out between the others)
FACTS = {fact_most, fact_most_static, fact_luck, fact_sf("next_shiny"), fact_tod("tod_MORN", "In the morning"), fact_rarest, fact_most_shiny,
    fact_sf("fastest"), fact_today, fact_drought_now, fact_rank(2), fact_sf("last_other"), fact_dv_avg(true), fact_perfect,
    fact_tod("tod_DAY", "During the day"), fact_sf("best_day"), fact_species_luck, fact_pace, fact_method("m_walk"),
    fact_sf("shiny_share"), fact_never_shiny, fact_week, fact_tod("tod_NITE", "At night"), fact_sf("fast_slow"), fact_overdue,
    fact_method("m_fish"), fact_dv_avg(false), fact_sf("longest_run"), fact_drought_record, fact_variety, fact_rank(3),
    fact_sf("avg_wait"), fact_busiest, fact_method("m_tree"), fact_busy_hour, fact_berries}
end
end
local nextFact = LAUNCHER_FACT_FIRST and (os.time() + LAUNCHER_FACT_FIRST) or tonumber(rec.factNext)
if not nextFact then nextFact = os.time() + math.random(FACT_MIN, FACT_MAX); rec.factNext = nextFact end
-- (one set under the old 12-24 hours: no later than the new longest wait)
if nextFact > os.time() + FACT_MAX then nextFact = os.time() + math.random(FACT_MIN, FACT_MAX); rec.factNext = nextFact end
local function run_fact()
    local turn = tonumber(rec.factTurn) or 0
    for i = 1, #FACTS do
        local okF, f = pcall(FACTS[(turn + i - 1) % #FACTS + 1])
        if okF and f then rec.factTurn = turn + i; return f end
    end
    return nil
end
local streakSeq = 0
local function milestones(species, atk, def, spe, spc, shiny)
    local name = (PokemonNames and PokemonNames[species]) or ("#" .. tostring(species))
    local total = Stats.totalEncounters or 0
    if count_milestone(total) then on_say(string.format("%s total encounters reached!", commas(total))) end
    local okC, c = pcall(Stats.species_encounter_count, species)
    if okC and c and species_milestone(c) then
        on_say(string.format("The %s %s%s of the run!", ordinal(c), AutocrystalSoftResetting and "" or "wild ", name))
    end
    pcall(fact_count, species, atk, def, spe, spc, shiny)
    -- (a fact now and then)
    if os.time() >= nextFact then
        pcall(fc_save)
        local okF, f = pcall(run_fact)
        if okF and f then on_say(f); nextFact = os.time() + math.random(FACT_MIN, FACT_MAX)
        else nextFact = os.time() + 3600 end                  -- (none yet: an hour on)
        rec.factNext = nextFact; save_records()
    end
    -- (the longest wait for a shiny, for the facts)
    local sinceNow = Stats.encountersSinceShiny or 0
    if not shiny and sinceNow > (tonumber(rec.droughtMax) or 0) then
        rec.droughtMax = sinceNow
        if sinceNow % 500 == 0 then save_records() end
    end
    -- The DVs
    local dvs = string.format("%d/%d/%d/%d", atk or 0, def or 0, spe or 0, spc or 0)
    -- (the day's counts and rare moments, for the #daily-log message - saved below)
    local dayDirty = false
    local NAME = name:upper()
    if atk == 15 and def == 15 and spe == 15 and spc == 15 then
        local t = string.format("Perfect %s! 15/15/15/15 - 1 in 65,536!", name)
        on_say(t); pcall(OverlayFeed.pin, t, PIN_DVS, species)
        day_count("dayPerfect"); day_moment("p" .. os.time() .. "_" .. species, 65536, "PERFECT DVS", NAME .. " 15/15/15/15"); dayDirty = true
    elseif atk == 0 and def == 0 and spe == 0 and spc == 0 then
        local t = string.format("The weakest %s there is! 0/0/0/0 - 1 in 65,536!", name)
        on_say(t); pcall(OverlayFeed.pin, t, PIN_DVS, species)
        day_count("dayZero"); day_moment("z" .. os.time() .. "_" .. species, 65536, "0/0/0/0 DVS", NAME .. " 0/0/0/0"); dayDirty = true
    elseif not shiny and atk and atk == def and def == spe and spe == spc then
        on_say(string.format("%s %s - four of a kind, 1 in %s!", name, dvs, one_in(14 / 65536)))
        day_count("dayQuads"); day_moment("q" .. os.time() .. "_" .. species, 65536 / 14, "FOUR OF A KIND", NAME .. " " .. dvs); dayDirty = true
    elseif not shiny and def == 10 and spe == 10 and spc == 10 and atk and not SHINY_ATK[atk] then
        on_say(string.format("Almost shiny! %s %s - only its Attack was off, 1 in %s.", name, dvs, one_in(1 / SHINY_ODDS)))
        day_count("dayAlmost"); day_moment("a" .. os.time() .. "_" .. species, SHINY_ODDS, "ALMOST SHINY", NAME .. " " .. dvs); dayDirty = true
    end
    -- DV records of the run, highest and lowest sum:
    -- said when one this rare is beaten (perfect and 0/0/0/0 have their own line)
    if atk and def and spe and spc then
        local sum, changed = atk + def + spe + spc, false
        local b0, w0 = rec.dayBest, rec.dayWorst
        day_dvs(name, sum)
        if rec.dayBest ~= b0 or rec.dayWorst ~= w0 then dayDirty = true end
        local hi, lo = tonumber(rec.high), tonumber(rec.low)
        if not hi or sum > hi then
            rec.high, rec.highName, changed = sum, name, true
            if hi and sum >= RECORD_HIGH and sum < 60 then
                on_say(string.format("Record high DVs: %s %s - %d of 60, 1 in %s!",
                    name, dvs, sum, one_in(SUM_AT_LEAST[sum] / 65536)))
            end
        end
        if not lo or sum < lo then
            rec.low, rec.lowName, changed = sum, name, true
            if lo and sum <= RECORD_LOW and sum > 0 then
                on_say(string.format("Record low DVs: %s %s - %d of 60, 1 in %s!",
                    name, dvs, sum, one_in((65536 - SUM_AT_LEAST[sum + 1]) / 65536)))
            end
        end
        if changed or dayDirty then save_records() end
    elseif dayDirty then
        save_records()
    end
    -- The same species in a row: said live, each time its odds pass 1 in
    -- 1,000, 10,000, ... (a 50% Pidgey: 11 in a row; a 5% one: 4)
    if AutocrystalSoftResetting or sole_here(species) then
        streak.species, streak.n, streak.odds, streak.said = nil, 0, 1, 0
    elseif species == streak.species then
        streak.n = streak.n + 1
        local p = odds_here(species)
        if p and p > 0 then streak.odds = streak.odds * math.min(1, p / 100) else streak.odds = 1 end
        local step = STREAK_STEPS[streak.said + 1]
        if step and streak.odds > 0 and 1 / streak.odds >= step then
            while STREAK_STEPS[streak.said + 1] and 1 / streak.odds >= STREAK_STEPS[streak.said + 1] do streak.said = streak.said + 1 end
            on_say(string.format("%d %s in a row - 1 in %s!", streak.n, name, one_in(streak.odds)))
        end
        -- (the day's part of it: from midnight - day_start sets n0/odds0)
        local dn, dodds = streak.n - (streak.n0 or 0), streak.odds / (streak.odds0 or 1)
        -- (a streak this rare: one of the day's rare moments, updated as it grows)
        if dodds > 0 and dodds <= 1 and DiscordDaily.tier(1 / dodds) then
            day_moment("s" .. tostring(streak.id), 1 / dodds, dn .. " IN A ROW", name:upper())
            save_records()
        end
        if dodds < 1 and dn > (tonumber(rec.dayStreak) or 0) then
            rec.dayStreak, rec.dayStreakName = dn, name
            rec.dayStreakOdds = (dodds < 1 and dodds > 0) and one_in(dodds) or ""
            save_records()
        end
    else
        streak.species, streak.n, streak.odds, streak.said = species, 1, 1, 0
        streak.n0, streak.odds0 = 0, 1
        streakSeq = streakSeq + 1
        streak.id = os.time() .. "_" .. streakSeq
    end
    -- No shiny for a long time: as it passes 1 in 10, 100, 1,000 hunts
    local since = Stats.encountersSinceShiny or 0
    if not shiny then
        for _, k in ipairs(DROUGHT_STEPS) do
            if dry(since) <= 1 / k and dry(since - 1) > 1 / k then
                on_say(string.format("%s encounters without a shiny - only 1 in %s hunts go this long.", commas(since), commas(k)))
            end
        end
    elseif since > 0 and 1 - dry(since) <= 1 / LUCK_ODDS then
        -- (a shiny soon after the last: since counts this one too)
        local H = require("data.shiny_history")
        if not H.loaded then pcall(H.load) end
        on_say(string.format(H.entries[1] and "A shiny only %s encounters after the last one - 1 in %s luck!"
            or "The first shiny after only %s encounters - 1 in %s luck!", commas(since), one_in(1 - dry(since))))
    end
    -- One species met a long time and never shiny: as its
    -- chance passes 20%, 10%, 5%, 1%, 0.1%. (Only species never shiny yet:
    -- the stats don't keep each species' count since its last shiny.)
    local okS, sc = pcall(Stats.species_shiny_count, species)
    if not shiny and okS and sc == 0 and okC and c then
        for _, p in ipairs(SPECIES_DRY_PCT) do
            if dry(c) <= p / 100 and dry(c - 1) > p / 100 then
                on_say(string.format("%s %s and no shiny yet - a %s%% chance to go this long.",
                    commas(c), name, p >= 1 and string.format("%d", p) or string.format("%.1f", p)))
            end
        end
    end
    -- A species over its odds: met per shiny (none
    -- yet: met so far) over 8,192, as the TARGETS VS THE ODDS card counts it
    -- - said when it
    -- reaches each whole number from ODDS_FROM, with the chance of so few
    -- shinies in that many (none yet: of going this long without one), and
    -- kept for the #daily-log message.
    if not shiny and okS and okC and c and c > 0 then
        local n = math.max(1, sc or 0)
        local x, before = math.floor(c / n / SHINY_ODDS), math.floor((c - 1) / n / SHINY_ODDS)
        if x >= ODDS_FROM and x > before then
            -- (at most sc shinies in c encounters, 1 in 8,192 each: the binomial's sum)
            local q = 1 / SHINY_ODDS
            local term = dry(c)
            local p = term
            for k = 0, (sc or 0) - 1 do
                term = term * (c - k) / (k + 1) * q / (1 - q)
                p = p + term
            end
            local okP, pct = pcall(DiscordDaily.pct, 1 / p)
            if not okP then pct = string.format("%.2f%%", p * 100) end
            if (sc or 0) == 0 then
                on_say(string.format("%s is at %dx the odds - %s met, no shiny yet. Only 1 in %s hunts for a shiny take this long (%s).",
                    name, x, commas(c), one_in(p), pct))
            else
                -- ("1 every 40,960" from the second on - with one it's the same as met)
                local every = sc > 1 and string.format(", 1 every %s", commas(math.floor(c / sc + 0.5))) or ""
                on_say(string.format("%s is at %dx the odds - %d shin%s in %s met%s. Only 1 in %s hunts get this few in that many (%s).",
                    name, x, sc, sc == 1 and "y" or "ies", commas(c), every, one_in(p), pct))
            end
            day_odd(NAME, x, 1 / p); save_records()
        end
    end
end
-- The day's recap, after midnight: the day's start kept in the
-- records file, so a restart in the day doesn't lose it.
-- (every money source but Joey's - OverlayFeed.moneyBy: Paras, Ralph...)
local function other_money()
    local n = 0
    for _, v in pairs(OverlayFeed.moneyBy or {}) do n = n + (tonumber(v) or 0) end
    return n
end
local function day_start()
    rec.day, rec.dayTotal, rec.dayShinies = os.date("%Y-%m-%d"), Stats.totalEncounters or 0, Stats.totalShinies or 0
    rec.dayJoey, rec.dayNames, rec.dayJoeyExp = joey.money, "", joey.exp
    rec.dayStreak, rec.dayStreakName, rec.dayStreakOdds = 0, "", ""
    -- (the #daily-log message's numbers - data/discord_daily.lua)
    rec.dayMoneyOther = other_money()
    rec.dayBerries = tonumber(OverlayFeed.berries) or 0
    rec.dayAlmost, rec.dayQuads, rec.dayPerfect, rec.dayZero = 0, 0, 0, 0
    rec.dayBest, rec.dayBestName, rec.dayWorst, rec.dayWorstName = "", "", "", ""
    rec.dayMoments, rec.dayMomentsMore, rec.dayMomentsCut, rec.dayJoeyLevels = "", 0, "", ""
    rec.dayOdds = ""
    -- (a streak going on at midnight: the new day counts it from here - its
    -- encounters before midnight were the day before's; the live "N in a
    -- row" lines keep the whole streak)
    streak.n0, streak.odds0 = streak.n, streak.odds
    save_records()
end
-- The #daily-log message's numbers for the day in rec (the day that ended,
-- or today so far for the test button).
local function daily_data()
    local enc = (Stats.totalEncounters or 0) - (tonumber(rec.dayTotal) or 0)
    local sh = (Stats.totalShinies or 0) - (tonumber(rec.dayShinies) or 0)
    -- (a day started before this was built has no dayMoneyOther: Joey's money only)
    local money = joey.money - (tonumber(rec.dayJoey) or joey.money)
    if tonumber(rec.dayMoneyOther) then money = money + other_money() - tonumber(rec.dayMoneyOther) end
    local names = {}
    for n in tostring(rec.dayNames or ""):gmatch("[^,]+") do names[#names + 1] = n end
    local moments = day_moments()
    for _, n in ipairs(names) do
        moments[#moments + 1] = {id = "h", oneIn = SHINY_ODDS, event = "SHINY", detail = tostring(n):upper()}
    end
    local d = {day = rec.day, encounters = math.max(0, enc), shinies = math.max(0, sh), shinyNames = names,
        almost = tonumber(rec.dayAlmost) or 0, quads = tonumber(rec.dayQuads) or 0,
        perfect = tonumber(rec.dayPerfect) or 0, zero = tonumber(rec.dayZero) or 0,
        money = math.max(0, money), exp = math.max(0, joey.exp - (tonumber(rec.dayJoeyExp) or joey.exp)),
        berries = tonumber(rec.dayBerries) and math.max(0, (tonumber(OverlayFeed.berries) or 0) - tonumber(rec.dayBerries)) or nil,
        berriesTotal = tonumber(OverlayFeed.berries) or 0,
        moments = moments, more =tonumber(rec.dayMomentsMore) or 0,
        odds = day_odds(),
        total = {encounters = Stats.totalEncounters or 0, shinies = Stats.totalShinies or 0, phase = OverlayFeed.phase,
            hours = math.floor((tonumber(OverlayFeed.runtime) or 0) / 3600), since = Stats.encountersSinceShiny or 0}}
    -- (Joey's EXP as levels, by who got them: the most first)
    local function party_level(sp)
        local ok, lv = pcall(function()
            local n = math.min(memory.readbyte(0xDCD7, "System Bus"), 6)
            for s = 0, n - 1 do
                if memory.readbyte(0xDCD8 + s, "System Bus") == sp then
                    return memory.readbyte(0xDCDF + s * 0x30 + 0x1F, "System Bus")
                end
            end
        end)
        return ok and lv or nil
    end
    d.expLevels = {}
    for item in tostring(rec.dayJoeyLevels or ""):gmatch("[^,]+") do
        local sp, l = item:match("^(%d+):([%d%.]+)$")
        if sp then
            local nm = (PokemonNames and PokemonNames[tonumber(sp)]) or ("#" .. sp)
            d.expLevels[#d.expLevels + 1] = {name = nm, levels = tonumber(l), level = party_level(tonumber(sp))}
        end
    end
    table.sort(d.expLevels, function(a, b) return a.levels > b.levels end)
    if tonumber(rec.dayBest) then d.best = {sum = tonumber(rec.dayBest), name = rec.dayBestName} end
    if tonumber(rec.dayWorst) then d.worst = {sum = tonumber(rec.dayWorst), name = rec.dayWorstName} end
    local n = tonumber(rec.dayStreak) or 0
    if n >= 3 then d.streak = {n = n, name = rec.dayStreakName, oneIn = tonumber((tostring(rec.dayStreakOdds or ""):gsub(",", ""))) or 0} end
    return d
end
-- Sends the #daily-log message (JSON) - or keeps it in the records file to
-- try again (no relay, or Discord failed): every DAILY_RETRY seconds for a
-- day (daily_retry, from the frame-end tick). Off (no webhook) or refused:
-- dropped - nothing to retry. Said in the log file only.
local DAILY_RETRY, DAILY_GIVE_UP = 600, 86400
-- What a reply means: "done" (sent; or off / refused - nothing to try
-- again), "retry" (the relay unreachable, or Discord failed), "unknown" (a
-- time-out: it may have gone out - not sent again, never twice in the channel).
local function daily_outcome(reply)
    if reply == "sent" or reply == "queued" then return "done" end      -- (queued: the relay's spool sends and retries it)
    if type(reply) ~= "string" then return "retry" end
    if reply:find("^off:") or reply:find("^refused:") then return "done" end
    if reply == "failed" then return "retry" end
    -- (comm.httpPost gives an error's text back: the relay not there at all - safe to try again)
    local low = reply:lower()
    if low:find("refused", 1, true) or low:find("no connection", 1, true) or low:find("unable to connect", 1, true) then return "retry" end
    return "unknown"
end
local DAILY_MAX_TRIES = 30
local function daily_send(key, json, first)
    local reply = DiscordDaily.send_json(key, json)
    local outcome = daily_outcome(reply)
    pcall(log_line, string.format("(Discord: daily log %s - %s.)", key, (tostring(reply or "the relay didn't answer"):match("^[^\r\n]*"))))
    if outcome == "retry" then
        if first then
            if rec.dailyPending and rec.dailyKey ~= key then
                rec.dailyNext, rec.dailyNextKey = json, key      -- (a newer day waits behind the one still trying)
            else
                rec.dailyPending, rec.dailyKey, rec.dailySince, rec.dailyTries = json, key, os.time(), 0
            end
        end
        if rec.dailyKey == key then
            rec.dailyTried = os.time()
            rec.dailyTries = (tonumber(rec.dailyTries) or 0) + 1
        end
    elseif rec.dailyKey == key then
        rec.dailyPending, rec.dailyKey, rec.dailySince, rec.dailyTried, rec.dailyTries = nil, nil, nil, nil, nil
    end
    save_records()
    return reply
end
local function daily_retry()
    -- (the day waiting behind: its turn)
    if not rec.dailyPending and rec.dailyNext then
        rec.dailyPending, rec.dailyKey, rec.dailySince, rec.dailyTried, rec.dailyTries = rec.dailyNext, rec.dailyNextKey, os.time(), nil, 0
        rec.dailyNext, rec.dailyNextKey = nil, nil
        save_records()
    end
    if not rec.dailyPending then return end
    if (tonumber(rec.dailyTries) or 0) >= DAILY_MAX_TRIES or os.time() - (tonumber(rec.dailySince) or 0) > DAILY_GIVE_UP then
        pcall(log_line, "(Discord: daily log " .. tostring(rec.dailyKey) .. " - given up after " .. tostring(rec.dailyTries or 0) .. " tries.)")
        pcall(Alerts.yellow, "dailygiveup", "The daily log didn't go out", "Given up on " .. tostring(rec.dailyKey) .. " after " .. tostring(rec.dailyTries or 0) .. " tries.")
        rec.dailyPending, rec.dailyKey, rec.dailySince, rec.dailyTried, rec.dailyTries = nil, nil, nil, nil, nil
        save_records()
        return
    end
    if os.time() - (tonumber(rec.dailyTried) or 0) < DAILY_RETRY then return end
    daily_send(rec.dailyKey or ("daily" .. os.time()), rec.dailyPending, false)
end
local function daily_on() return (GuiSettings.get_text("play_discord_daily") or "") ~= "" end
local function day_check()
    if not rec.day then day_start(); return end
    if rec.day == os.date("%Y-%m-%d") then return end
    local enc = (Stats.totalEncounters or 0) - (tonumber(rec.dayTotal) or 0)
    local sh = (Stats.totalShinies or 0) - (tonumber(rec.dayShinies) or 0)
    local money = joey.money - (tonumber(rec.dayJoey) or 0)
    local exp = joey.exp - (tonumber(rec.dayJoeyExp) or joey.exp)
    -- (the busiest day, for the facts)
    if enc > (tonumber(rec.busiest) or 0) then rec.busiest, rec.busiestDay = enc, rec.day end
    local y, m, d = rec.day:match("^(%d+)-(%d+)-(%d+)$")
    local yesterday = os.date("%Y-%m-%d", os.time() - 86400) == rec.day
    local when = yesterday and "Yesterday" or (y and os.date("%A %B %d", os.time({year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12})) or rec.day)
    local shinyText = sh <= 0 and "no shiny" or string.format("%d shin%s (%s)", sh, sh == 1 and "y" or "ies", (rec.dayNames or ""):gsub(",", ", "))
    local n = tonumber(rec.dayStreak) or 0
    local streakText = ""
    if n >= 3 and (rec.dayStreakName or "") ~= "" then
        streakText = string.format(", longest streak %d %s in a row%s", n, rec.dayStreakName,
            (rec.dayStreakOdds or "") ~= "" and (" (1 in " .. rec.dayStreakOdds .. ")") or "")
    end
    if enc > 0 then
        on_say(string.format("%s%s: %s encounters, %s, $%s from Joey%s%s.", when, yesterday and "'s recap" or " recap", commas(enc), shinyText,
            commas(math.max(0, money)), exp > 0 and string.format(" (%s EXP for the party)", commas(exp)) or "", streakText))
        if daily_on() then
            local okD, json = pcall(function() return DiscordDaily.build(daily_data()) end)
            if okD then pcall(daily_send, "daily" .. rec.day:gsub("-", ""), json, true)
            else pcall(log_line, "(Discord: the daily log didn't build: " .. tostring(json) .. ")") end
        end
    end
    day_start()
end
-- Pokerus: the party's Pokerus byte (party
-- struct +$1C: strain, days left), read after each battle. A new case:
-- said and pinned; the game's odds - 3 in 65,536 per won battle, only
-- once the player has reached Goldenrod, only with nobody infected; it
-- then spreads 1 in 3 per won battle to a neighbour in the party.
local pkrsKnown = nil          -- (the infected ones seen: species + DVs; nil - not looked yet)
local function pokerus_check()
    local ok, GS = pcall(require, "data.game_state")
    if not (ok and GS and GS.read8 and GS.ADDR) then return end
    local A = GS.ADDR
    local n = GS.read8(A.partyCount)
    if not n or n > 6 then return end
    local now, any = {}, false
    for i = 0, n - 1 do
        local base = A.partyMon1 + i * A.partyMonLength
        local b = GS.read8(base + 0x1C) or 0
        if b % 16 > 0 then
            local sp = GS.read8(base)
            now[#now + 1] = {key = sp .. ":" .. (GS.read8(base + 0x15) or 0) .. ":" .. (GS.read8(base + 0x16) or 0), species = sp}
        end
    end
    if pkrsKnown == nil then                    -- (what the party has at the start: not news)
        pkrsKnown = {}
        for _, m in ipairs(now) do pkrsKnown[m.key] = true end
        return
    end
    local hadAny = next(pkrsKnown) ~= nil
    for _, m in ipairs(now) do
        if not pkrsKnown[m.key] then
            pkrsKnown[m.key] = true
            local nm = (PokemonNames and PokemonNames[m.species]) or ("#" .. tostring(m.species))
            if hadAny then
                on_say(string.format("The Pokerus spread to %s - 1 in 3 per won battle.", nm))
            else
                local t = string.format("Pokerus! %s caught it - 3 in 65,536 per won battle (1 in 21,845)!", nm)
                on_say(t); pcall(OverlayFeed.pin, t, PIN_DVS, m.species)
                day_moment("k" .. os.time() .. "_" .. m.species, 65536 / 3, "POKERUS", nm:upper()); pcall(save_records)
            end
            hadAny = true
        end
    end
end
-- ------------------------------------------------ Discord: the shiny / perfect DV channel
-- A shiny:
-- its message goes out at once ("Catching it...") and is edited with the
-- result when the battle's over (on_catch_result). A perfect / 0-0-0-0
-- one: one message once its battle's over - its own catch result, else
-- the next thing that happens after it (the walk on, the next encounter):
-- the bot ran from it. Nothing without a webhook (play_discord_shiny).
local discordShiny, discordDv = nil, nil      -- {key, info} waiting for their result
local function discord_on() return (GuiSettings.get_text("play_discord_shiny") or "") ~= "" end
local function discord_totals(info)
    info.met = Stats.species_encounter_count(info.species)
    info.speciesShinies = Stats.species_shiny_count(info.species)
    info.speciesPerfect = Stats.species_perfect_count(info.species)
    info.speciesZero = Stats.species_perfect_negative_count(info.species)
    info.totalEncounters, info.totalShinies = Stats.totalEncounters, Stats.totalShinies
    local p, z = 0, 0
    for _, n in pairs(Stats.speciesPerfect or {}) do p = p + n end
    for _, n in pairs(Stats.speciesPerfectNegative or {}) do z = z + n end
    info.runPerfect, info.runZero = p, z
    local u = 0
    for _, n in pairs(Stats.speciesShinies or {}) do if n > 0 then u = u + 1 end end
    info.uniqueShinies = u
    -- (since the last shiny: a shiny's own count is set when it's met - Stats
    -- starts again from 0 then; a perfect / 0-0-0-0 one: the count now)
    if info.kind ~= "shiny" then info.since = Stats.encountersSinceShiny end
end
local function discord_info(species, level, atk, def, spe, spc, kind)
    local info = {species = species, name = (PokemonNames and PokemonNames[species]) or ("#" .. tostring(species)),
        level = level, atk = atk or 0, def = def or 0, spe = spe or 0, spc = spc or 0, kind = kind,
        place = AutocrystalCurrentLocation, mention = DiscordShiny.mention(GuiSettings.get_text("play_discord_ping"))}
    -- (perfect / 0-0-0-0 DVs ping their own role when the server setup saved
    -- one - discord-server\setup_server.py writes play_discord_ping_dv)
    local dvPing = GuiSettings.get_text("play_discord_ping_dv") or ""
    if kind ~= "shiny" and dvPing ~= "" then info.mention = DiscordShiny.mention(dvPing) end
    pcall(function() info.time = require("data.game_state").time_of_day() end)
    pcall(discord_totals, info)
    return info
end
local function discord_send(action, key, info)
    local channel = nil
    if info.kind ~= "shiny" and (GuiSettings.get_text("play_discord_" .. DiscordShiny.CHANNEL_DV) or "") ~= "" then
        channel = DiscordShiny.CHANNEL_DV
    end
    local reply = DiscordShiny.send(action, key, info, channel)
    pcall(log_line, string.format("(Discord: %s %s - %s.)", action, key, tostring(reply or "the relay didn't answer")))
    return reply
end
-- The perfect / 0-0-0-0 one's message, now its battle's over.
local function discord_dv_done(outcome, balls)
    if not discordDv then return end
    local d = discordDv
    discordDv = nil
    d.info.result = {outcome = outcome, balls = balls}
    discord_send("send", d.key, d.info)
end
-- A shiny's result is autosaved on the first calm walk step after the
-- write second, so a restart never undoes a catch and never gives a
-- lost one a second try.
local autosaveAfterShiny, lastWrite = false, nil
-- Shiny clips. The bot only writes a
-- request - logs/clip_<time>_<species>.txt, key=value lines, when the
-- battle's over; linux/clip_service.py cuts it from the stream's pieces,
-- uploads it and posts it. A file write, nothing that waits.
local clip_seen, clip_done
do
    local loaded, events = pcall(require, "data.clip_events")
    if loaded then
        pcall(event.onframeend, function() pcall(events.tick) end, "Clip battle times")
    end
    local pending = nil
    clip_seen = function(species, atk, def, spe, spc, took, wanted)
        pending = {species = species, t0 = os.time(), dvs = string.format("%d/%d/%d/%d", atk or 0, def or 0, spe or 0, spc or 0),
            took = took, needed = wanted == true or wanted == "gift", rate = odds_here(species), first = false}
        if loaded and wanted then
            local owned = require("data.collection").all()
            if wanted == "gift" then
                -- (it's in the party already: not counted as an earlier one)
                for i, m in ipairs(owned) do
                    if m.species == species and m.dvs and m.dvs[1] == atk * 16 + def and m.dvs[2] == spe * 16 + spc then
                        owned = {table.unpack(owned)}
                        table.remove(owned, i)
                        break
                    end
                end
            end
            pending.first = events.first_family(species, require("data.battle_data").evos, Stats,
                owned, require("data.shiny_history").entries, OverlayFeed.shiny_entries())
        end
    end
    clip_done = function(res)
        local p = pending
        if not p or type(res) ~= "table" or res.species ~= p.species then return end
        pending = nil
        -- (an egg: nothing to see yet; a gift is cut around its STATS page)
        if res.egg then return end
        local gift = res.outcome == "received" and type(res.clip) == "table" and res.clip or nil
        local sp = p.species
        local phase = res.phase or OverlayFeed.phase
        local caught = res.outcome == "caught"
        if caught then
            pcall(Stats.record_catch, sp)
        elseif res.outcome ~= "received" then
            pcall(OverlayFeed.mark_missed, sp)
            pcall(require("data.shiny_history").mark_missed, sp)
        end
        local name = (PokemonNames and PokemonNames[sp]) or ("#" .. tostring(sp))
        local lines = {
            "species=" .. sp, "name=" .. name,
            "start=" .. (gift and gift.talk - 2 or p.t0 - 5), "end=" .. (gift and gift.left and gift.left + 1 or os.time() + 2),
            "outcome=" .. tostring(res.outcome or "?"),
            "needed=" .. tostring(p.needed), "first_catch=" .. tostring((caught or gift ~= nil) and p.first), "rate=" .. tostring(p.rate or ""),
            "phase=" .. (phase and phase.total and (phase.caught .. "/" .. phase.total) or "-"),
            "nickname=" .. (res.nickname or ""), "namer=" .. (res.namer or ""), "entries=" .. (res.entries or ""),
            "number=" .. tostring(tonumber((Stats.speciesShinies or {})[sp]) or 1),
            "dvs=" .. p.dvs, "took=" .. tostring(p.took or ""),
            "total=" .. tostring(Stats.totalEncounters or ""), "shinies=" .. tostring(Stats.totalShinies or ""),
            "runtime=" .. tostring(OverlayFeed.runtime or ""),
            "place=" .. tostring(AutocrystalCurrentLocation or ""),
            "when=" .. os.date("%Y-%m-%d %H:%M"),
        }
        if gift and gift.shown then
            lines[#lines + 1] = "talk=" .. gift.talk
            lines[#lines + 1] = "named=" .. gift.named
            lines[#lines + 1] = "shown=" .. gift.shown
        end
        local path = Paths.log_path(string.format("clip_%d_%d.txt", os.time(), sp))
        if loaded then return events.write(path, lines, res.outcome) end
        local f = io.open(path .. ".part", "w")
        if not f then return end
        f:write(table.concat(lines, "\n"), "\n")
        f:close()
        os.rename(path .. ".part", path)
    end
end
local function on_catch_result(res)
    if type(res) ~= "table" then return end
    if res.shiny then pcall(clip_done, res) end
    if res.shiny then autosaveAfterShiny = true end
    if res.shiny and res.nickname then
        pcall(OverlayFeed.note_nickname, res.species, res.nickname, res.namer)
    end
    if res.shiny and discordShiny and discordShiny.info.species == res.species then
        local d = discordShiny
        discordShiny = nil
        d.info.nickname, d.info.namer = res.nickname, res.namer
        d.info.result = {outcome = res.outcome, balls = res.balls}
        pcall(discord_totals, d.info)
        discord_send("edit", d.key, d.info)
    elseif not res.shiny and discordDv and discordDv.info.species == res.species then
        discord_dv_done(res.outcome, res.balls)
    end
end
-- (after the encounter's own numbers are in: Stats has counted it)
local function discord_encounter(species, level, atk, def, spe, spc, shiny, phase, prevShinyTime)
    if not discord_on() then return end
    local kind = shiny and "shiny"
        or (atk == 15 and def == 15 and spe == 15 and spc == 15) and "perfect"
        or (atk == 0 and def == 0 and spe == 0 and spc == 0) and "zero" or nil
    if not kind then return end
    local info = discord_info(species, level, atk, def, spe, spc, kind)
    local key = string.format("%s%d_%d", kind, os.time(), species)
    if kind == "shiny" then
        info.phase, info.since = phase, phase
        info.phaseSecs = prevShinyTime and (os.time() - prevShinyTime) or nil
        info.result = {outcome = "pending"}
        discordShiny = {key = key, info = info}
        discord_send("send", key, info)
    else
        discordDv = {key = key, info = info}
    end
end

local function on_encounter(species, level, atk, def, spe, spc, shiny, wanted)
    pcall(day_check)
    pcall(pokerus_check)                        -- (the last battle's end: Pokerus is rolled then)
    pcall(discord_dv_done, "ran")               -- (the last one's battle is over: ran from it)
    -- (the real shininess: the testing switch doesn't count regular ones as shinies here)
    pcall(Stats.record_encounter, species, (atk or 0) * 16 + (def or 0), (spe or 0) * 16 + (spc or 0))
    -- (only a species Stats counts too: a bad read never makes a record, a streak or a rare moment)
    if not Stats.is_valid_species or Stats.is_valid_species(species) then
        pcall(milestones, species, atk, def, spe, spc, shiny)
    end
    -- (for the Discord message: the encounters this shiny took, and when the last one was)
    local phase, prevShinyTime = Stats.encountersSinceShiny, nil
    pcall(function()
        local H = require("data.shiny_history")
        if not H.loaded then H.load() end
        prevShinyTime = H.entries[1] and H.entries[1].time
    end)
    if shiny then
        if wanted ~= nil then
            pcall(function()
                local chat = require("data.chat")
                chat.reply(chat.appearance(PokemonNames[species], wanted))
            end)
        end
        pcall(clip_seen, species, atk, def, spe, spc, phase, wanted)
    end
    pcall(OverlayFeed.note_encounter, species, atk, def, spe, spc, shiny, nil)
    if shiny then
        -- (the big news: pinned at the top of the overlay's log for 8 hours (OverlayFeed.PIN_HOURS))
        local sname = (PokemonNames and PokemonNames[species]) or ("#" .. tostring(species))
        pcall(OverlayFeed.pin, string.format("A shiny %s! DVs %d/%d/%d/%d.", sname, atk or 0, def or 0, spe or 0, spc or 0), PIN_SHINY, species)
        local before = Stats.lastShinySpeciesId
        local okR, run = pcall(function()
            local H = require("data.shiny_history")
            if not H.loaded then H.load() end
            local r = ShinyFacts.on_shiny(rec, species, phase, Stats.totalEncounters or 0, Stats.speciesEncounters or {}, odds_here(species), H.entries)
            save_records()
            return r
        end)
        pcall(Stats.record_shiny, species)
        local okN, nShiny = pcall(Stats.species_shiny_count, species)
        if okN and type(nShiny) == "number" and shiny_milestone(nShiny) then
            on_say(string.format("That's the %s shiny %s of the run!", ordinal(nShiny), sname))
        end
        if before == species and not sole_here(species) then
            local okT, text = pcall(function() return require("data.shiny_history").again_text(sname, phase, prevShinyTime, os.time()) end)
            text = okT and text or string.format("Shiny %s again - the last shiny was one too!", sname)
            local okL, line = pcall(ShinyFacts.run_line, sname, okR and run or nil, text)
            on_say(okL and line or text)
        end
        -- (the day's recap names them)
        if rec.day then
            rec.dayNames = (rec.dayNames ~= nil and rec.dayNames ~= "") and (rec.dayNames .. "," .. sname) or sname
            pcall(save_records)
        end
        -- Capture the encounter before the battle advances.
        local okSave, path = pcall(ShinySavestate.save, sname)
        on_say(okSave and path and ("(Shiny savestate: " .. path:match("[^/\\]+$") .. ".)") or "(Couldn't save the shiny savestate.)")
        lastWrite = os.time()
        autosaveAfterShiny = true
    end
    pcall(discord_encounter, species, level, atk, def, spe, spc, shiny, phase, prevShinyTime)
end

-- Autosaves (1.2.0's Kill mode keeps them too): every AUTOSAVE_MINUTES of
-- running, between moves on the map (data/walker.lua's on_walk), a
-- savestate in autosaves/ - two taking turns (play_autosave_1/_2.State),
-- so a bad one never leaves you without the one before. For a crash or an
-- emulator problem - not for retries.
local AUTOSAVE_MINUTES = LAUNCHER_AUTOSAVE_MINUTES or 30
local lastAutosave, autosaveSlot = os.time(), 1
local function autosave_now()
    local now = os.time()
    if lastWrite == now then return end
    lastWrite, lastAutosave = now, now
    local file = "play_autosave_" .. autosaveSlot .. ".State"
    local path = LAUNCHER_AUTOSAVE_DIR and (LAUNCHER_AUTOSAVE_DIR .. file) or Paths.autosave_path(file)
    local ok = false
    pcall(function() ok = savestate.save(path, true) end)
    if not ok then local f = io.open(path, "rb"); if f then f:close(); ok = true end end
    on_say(ok and string.format("(Autosaved: %s.)", file) or "(Couldn't autosave.)")
    autosaveSlot = 3 - autosaveSlot
end
local function on_walk(calm, saved)
    pcall(discord_dv_done, "ran")               -- (a perfect / 0-0-0-0 one's battle is over)
    local now = os.time()
    if saved then lastWrite, autosaveAfterShiny = now, true end
    if not calm or lastWrite == now then return end
    if not autosaveAfterShiny and now - lastAutosave < AUTOSAVE_MINUTES * 60 then return end
    autosaveAfterShiny = false
    autosave_now()
end
-- (data/soft_reset.lua, right after the game's own save at a soft-reset
-- spot: the starter's resets can run for days without a walk step, and the
-- watchdog needs an autosave to start BizHawk again from - the VM's first
-- run, 2026-12-16, had none. Saved there, it matches the game's save.)
AutocrystalAutosaveNow = autosave_now
-- The overlay's numbers and clock, every frame (cheap: it posts only what
-- changed, at most every few seconds) - also while the bot runs, which
-- blocks the main loop below.
-- The clock, what lives here and the place: the Game Assistant's readers
-- (live_view.lua, its window stays shut) and the map's name.
LiveView = require("live_view")
local LocationNames = require("data.location_names")
local placeTick = 0
local function update_place()
    placeTick = placeTick + 1
    if placeTick % 30 ~= 0 then return end
    if emu.getsystemid() == "NULL" or memory.readbyte(0x141) ~= 0x54 then AutocrystalCurrentLocation = nil; AutocrystalOnMap = nil; return end
    local wram = require("data.frame_search").wram
    local name = LocationNames[wram(0xDCB5) .. ":" .. wram(0xDCB6)]
    -- (on a map or not - not: the title screen between soft resets; the
    -- overlay keeps the last real clock then - data/overlay_feed.lua)
    AutocrystalOnMap = name ~= nil
    if name and AutocrystalPinnedLocation and name ~= AutocrystalPinnedLocation then AutocrystalPinnedLocation = nil end
    AutocrystalCurrentLocation = name or AutocrystalPinnedLocation
end
-- RUNTIME on the overlay: how long the bot has run (Start to Stop), over
-- every session, kept in modules/data/play_runtime.txt (seconds). Delete
-- that file to start it from 0 again.
local RUNTIME_FILE = LAUNCHER_RUNTIME_FILE or (script_dir .. "modules/data/play_runtime.txt")
local runtime, runtimeAt, runtimeSaved, runtimeWritten = 0, nil, os.time(), nil
do
    local f = io.open(RUNTIME_FILE, "r")
    if f then runtime = math.max(0, math.floor(tonumber(f:read("l") or "") or 0)); f:close() end
    runtimeWritten = runtime
end
local function save_runtime()
    if runtime == runtimeWritten then return end
    local f = io.open(RUNTIME_FILE, "w")
    if f then f:write(tostring(runtime), "\n"); f:close(); runtimeWritten = runtime end
end
local function update_runtime()
    local now = os.time()
    if running then
        if runtimeAt then runtime = runtime + (now - runtimeAt) end
        runtimeAt = now
    elseif runtimeAt then
        runtimeAt = nil
        save_runtime()                    -- (stopped: saved straight away)
    end
    if now - runtimeSaved >= 30 then runtimeSaved = now; save_runtime() end
    OverlayFeed.runtime = runtime
end
-- MONEY FROM JOEY on the overlay: what his rematches paid, over every
-- session, kept in modules/data/play_joey_money.txt: the money, then the
-- wins, then each win of the last 24 hours ("time amount"), then the
-- party's EXP from his battles. Delete that file to start it from 0 again.
local JOEY_FILE = LAUNCHER_JOEY_FILE or (script_dir .. "modules/data/play_joey_money.txt")
do
    local f = io.open(JOEY_FILE, "r")
    if f then
        joey.money = math.max(0, math.floor(tonumber(f:read("l") or "") or 0))
        joey.wins = tonumber(f:read("l") or "")
        for line in f:lines() do
            local t, a = line:match("^(%d+) (%d+)$")
            if t then joey.recent[#joey.recent + 1] = {tonumber(t), tonumber(a)} end
            local e = line:match("^exp (%d+)$")
            if e then joey.exp = tonumber(e) end
        end
        f:close()
    end
    OverlayFeed.joey = joey.money
end
-- BERRIES COLLECTED on the overlay: fruit trees
-- picked beside the way, over every session - data/berries.lua keeps the
-- count in modules/data/play_berries.txt (delete it to start from 0).
do
    local f = io.open(script_dir .. "modules/data/play_berries.txt", "r")
    if f then OverlayFeed.berries = math.max(0, math.floor(tonumber(f:read("l") or "") or 0)); f:close() end
    -- (a day begun before the card counted berries: from now on - 2026-11-23)
    if rec.day and not tonumber(rec.dayBerries) then rec.dayBerries = tonumber(OverlayFeed.berries) or 0; save_records() end
end
local function on_berries(n) if type(n) == "number" then OverlayFeed.berries = n end end
local function on_joey(gained, exp, levels)
    if type(gained) ~= "number" or gained <= 0 then return end
    if type(exp) == "number" and exp > 0 then joey.exp = joey.exp + math.floor(exp) end
    -- rec.dayJoeyLevels "species:levels,..."
    if type(levels) == "table" and #levels > 0 and rec.day then
        local by = {}
        for item in tostring(rec.dayJoeyLevels or ""):gmatch("[^,]+") do
            local sp, l = item:match("^(%d+):([%d%.]+)$")
            if sp then by[tonumber(sp)] = tonumber(l) end
        end
        for _, g in ipairs(levels) do
            if type(g) == "table" and tonumber(g[1]) and tonumber(g[2]) then by[tonumber(g[1])] = (by[tonumber(g[1])] or 0) + tonumber(g[2]) end
        end
        local parts = {}
        for sp, l in pairs(by) do parts[#parts + 1] = string.format("%d:%.3f", sp, l) end
        table.sort(parts)
        rec.dayJoeyLevels = table.concat(parts, ",")
        pcall(save_records)
    end
    pcall(pokerus_check)                        -- (a won battle: Pokerus may come with it)
    gained = math.floor(gained)
    -- (a file from before the wins were kept: as many as its money at this pay)
    joey.wins = (joey.wins or math.floor(joey.money / gained + 0.5)) + 1
    joey.money = joey.money + gained
    local now, keep = os.time(), {}
    for _, r in ipairs(joey.recent) do if now - r[1] < 86400 then keep[#keep + 1] = r end end
    keep[#keep + 1] = {now, gained}
    joey.recent = keep
    OverlayFeed.joey = joey.money      -- (the feed's next post, within 5 s, shows it)
    local f = io.open(JOEY_FILE, "w")
    if f then
        f:write(tostring(joey.money), "\n", tostring(joey.wins), "\n")
        for _, r in ipairs(keep) do f:write(r[1], " ", r[2], "\n") end
        f:write("exp ", tostring(joey.exp), "\n")
        f:close()
    end
end
-- MONEY FROM <the section's source>: what each other source
-- brought over every session, kept in modules/data/play_money.txt, a
-- "key amount" line each ("paras 7500", "ralph 1680"). Joey's stays in his
-- own file. Delete it to start them from 0 again.
local MONEY_FILE = LAUNCHER_MONEY_FILE or (script_dir .. "modules/data/play_money.txt")
do
    local f = io.open(MONEY_FILE, "r")
    if f then
        for line in f:lines() do
            local k, a = line:match("^(%S+) (%d+)$")
            if k then OverlayFeed.moneyBy[k] = tonumber(a) end
        end
        f:close()
    end
end
local function on_money(key, gained)
    if type(gained) ~= "number" or gained <= 0 or type(key) ~= "string" then return end
    if key == "joey" then return on_joey(gained) end
    OverlayFeed.moneyBy[key] = (OverlayFeed.moneyBy[key] or 0) + math.floor(gained)
    local keys = {}
    for k in pairs(OverlayFeed.moneyBy) do keys[#keys + 1] = k end
    table.sort(keys)
    local f = io.open(MONEY_FILE, "w")
    if f then
        for _, k in ipairs(keys) do f:write(k, " ", tostring(OverlayFeed.moneyBy[k]), "\n") end
        f:close()
    end
end
-- (the frame-end parts in a block, down to the onframeend: the main chunk
-- is near Lua's 200 locals - 2026-12-12)
do
-- (each part timed when the profiler's on - profile_on.txt)
local function timed(name, fn) return AutocrystalProfiler and AutocrystalProfiler.timed(name, fn) or fn end
local fe_runtime = timed("frame end: runtime", function() return update_runtime() end)
local fe_live = timed("frame end: live view", function(...) return LiveView.tick(...) end)
local fe_place = timed("frame end: place", function() return update_place() end)
local fe_feed = timed("frame end: overlay feed", function(...) return OverlayFeed.tick(...) end)
local okB, Backups = pcall(require, "data.backups")
local fe_backup = timed("frame end: backups", function() if okB and Backups then Backups.tick(log_line) end end)
-- The relays as files, once they say they take them: the overlay relay's /messages says "inbox":true; the Discord
-- relay's log says "running ... (spool" since this launcher started. A
-- relay from before (BizHawk not restarted - it keeps the port) doesn't:
-- the web, as before. Looked at every 5 s for the first 3 minutes.
local relayCheck = {started = os.time(), next = 0, overlayNext = 0, overlay = nil, discord = nil}
local function relays_check()
    local now = os.time()
    if now < relayCheck.next or (relayCheck.overlay ~= nil and relayCheck.discord ~= nil) then return end
    relayCheck.next = now + 5
    local late = now - relayCheck.started > 180
    -- (the overlay asked over the web - a call the emulator waits on: not in
    -- the first seconds, while the relay starts, and a minute apart after one
    -- that got no answer; review, 2026-11-20)
    if relayCheck.overlay == nil and now >= relayCheck.overlayNext and now - relayCheck.started >= 3 then
        local ok, reply = pcall(comm.httpGet, "http://127.0.0.1:5012/messages?since=999999999")
        if not (ok and type(reply) == "string" and reply:find('"latest"', 1, true)) then relayCheck.overlayNext = now + 60 end
        if ok and type(reply) == "string" and reply:find('"latest"', 1, true) then
            relayCheck.overlay = reply:find('"inbox"%s*:%s*true') ~= nil
            if relayCheck.overlay then
                require("data.overlay").INBOX = LAUNCHER_OVERLAY_INBOX or fast_path("overlay_inbox.jsonl")
                pcall(log_line, "(The overlay relay reads the bot's lines from a file now - no waiting on it.)")
            else
                pcall(log_line, "(The overlay relay is an older one - restart BizHawk for the stutter-free file way.)")
            end
        elseif late then relayCheck.overlay = false end
    end
    if relayCheck.discord == nil and not LAUNCHER_TEST_KEEP then
        local f = io.open(Paths.log_path("discord_relay_log.txt"), "rb")
        local text = ""
        if f then
            local size = f:seek("end") or 0
            f:seek("set", math.max(0, size - 8192))
            text = f:read("a") or ""
            f:close()
        end
        local since = os.date("%Y-%m-%d %H:%M:%S", relayCheck.started - 5)
        for stamp, rest in text:gmatch("(%d%d%d%d%-%d%d%-%d%d %d%d:%d%d:%d%d)  Discord relay running([^\r\n]*)") do
            if stamp >= since and rest:find("spool", 1, true) then relayCheck.discord = true end
        end
        if relayCheck.discord then
            require("data.discord_spool").DIR = Paths.log_path("")
            pcall(log_line, "(The Discord relay takes the messages as files now - no waiting on Discord.)")
            pcall(Alerts.flush)   -- (alerts raised before this - the watchdog's restart alert)
        elseif late then
            relayCheck.discord = false
            pcall(log_line, "(The Discord relay is an older one - restart BizHawk for the stutter-free file way.)")
        end
    end
end
-- (every 15 s: a relay dead, hung or old is started again - data/relay_watch.lua)
local relayWatchNext = os.time() + 15
local function relays_heal()
    local now = os.time()
    if now < relayWatchNext then return end
    relayWatchNext = now + 15
    -- (one that may be missing on this PC - the chat reader needs Node: up
    -- to three starts in a row without a heartbeat, then it's left alone)
    for _, r in ipairs(relays) do
        local hb = r.optional and RelayWatch.parse(read_file(r.file))
        if hb and now - hb.time <= RelayWatch.STALE then r.tries = 0 end
    end
    for _, d in ipairs(RelayWatch.due(now, relays, read_file)) do
        for _, r in ipairs(relays) do
            if r.name == d.name and not (r.skipInTests and LAUNCHER_TEST_KEEP) and not r.givenUp then
                r.tries = (r.tries or 0) + 1
                if r.optional and r.tries > 3 then
                    r.givenUp = true
                    pcall(log_line, string.format("(The %s relay doesn't come up - see its log in logs; it's off until the next restart.)", r.name))
                else
                    pcall(log_line, string.format("(The %s relay: %s - starting it again.)", r.name, d.why))
                    pcall(Alerts.yellow, "relay_" .. r.name, "The " .. r.name .. " relay was started again", d.why)
                    relay_start(r)
                end
            end
        end
    end
end
local fe_relays = timed("frame end: relays", function() relays_check(); relays_heal() end)
-- YouTube chat's commands in the game: data/chat.lua reads the lines the
-- chat reader writes (the relays, above) - a few bytes from a file twice a
-- second, never a web call - and runs the polls (data/chat_poll.lua: where
-- the hunt goes next, who leads); their box goes into the overlay's file,
-- their lines into the log like the bot's own. Not in the tests.
local fe_chat = function() end
do
    local okChat, Chat = pcall(require, "data.chat")
    if okChat and not LAUNCHER_TEST_KEEP then
        pcall(Chat.setup, {file = Paths.log_path("chat_inbox.tsv"), settings = script_dir .. "youtube.txt",
            state = Paths.log_path("chat_votes_state.txt"), status = Paths.log_path("youtube_chat_status.txt"),
            say = function(text) return on_say(text) end, log = log_line})
        fe_chat = timed("frame end: chat", function() return Chat.tick() end)
    elseif not okChat then
        pcall(log_line, "(Chat commands are off: " .. tostring(Chat) .. ")")
    end
end
-- (the day's end once a minute, also while nothing is met - the #daily-log
-- message goes out after midnight even when the bot is stopped or between
-- encounters - and a daily log that didn't go out tried again)
local dailyTick = os.time()
local memCheckAt, MEM_ALERT_MB = nil, 400
local fe_daily = timed("frame end: daily log", function()
    if os.time() - dailyTick < 60 then return end
    dailyTick = os.time()
    pcall(day_check)
    pcall(daily_retry)
    -- (the script's own memory, once an hour into the log - a yellow alert past
    -- MEM_ALERT_MB: something growing over weeks shows long before it hurts)
    if os.time() - (memCheckAt or 0) >= 3600 then
        memCheckAt = os.time()
        local mb = collectgarbage("count") / 1024
        pcall(log_line, string.format("(Lua memory: %.0f MB.)", mb))
        if mb > MEM_ALERT_MB then pcall(Alerts.yellow, "memory", "The bot's memory is growing", string.format("%.0f MB in use (over %d).", mb, MEM_ALERT_MB)) end
    end
end)
-- A savestate on request - a planned restart (linux/safe_restart.sh, a
-- deploy): logs/save_now.txt asks, an autosave is made at once and
-- logs/save_done.txt says when; the restart then loads THAT state, not one
-- up to 30 minutes old.
-- The frame beat (Linux): emu.framecount() into /dev/shm/autocrystal-frame_beat.txt every
-- 30 frames - the watchdog nudges BizHawk's window only when it stops
-- moving (its nudge every 15 s, needed for the rare Xvfb freeze, itself
-- stalled the game 50-450 ms; 2026-12-18).
-- And only once the bot plays again: its first step, or a battle it's in - at
-- most PLAYING_WAIT seconds after the Start. logs/playing.txt says when
-- (linux/safe_restart.sh waits for it before its own "off").
maintOffPending = false
local maintOffAt, maintSince, maintSteps, maintPlaying = nil, nil, nil, false
local PLAYING_WAIT = 120
local function playing_again()
    local W, S = package.loaded["data.walker"], package.loaded["data.game_state"]
    -- (steps since this Start: the walker's count goes on over a Stop and
    -- Start in the same BizHawk)
    local steps = type(W) == "table" and tonumber(W.stepsTaken) or 0
    if maintSteps == nil or steps < maintSteps then maintSteps = steps end
    if steps > maintSteps then return true end
    local okB, battle = pcall(function() return type(S) == "table" and S.in_battle and S.in_battle() end)
    if okB and battle then return true end
    return maintSince ~= nil and os.time() - maintSince >= PLAYING_WAIT
end
local fe_maint_inbox = function()
    if not maintOffPending then maintOffAt, maintSince, maintSteps, maintPlaying = nil, nil, nil, false; return end
    maintSince = maintSince or os.time()
    maintPlaying = maintPlaying or playing_again()
    local Overlay, Feed = package.loaded["data.overlay"], package.loaded["data.overlay_feed"]
    if not (Overlay and Overlay.INBOX and Feed and Feed.last_state) then return end
    if not maintOffAt and not maintPlaying then return end
    if not maintOffAt then
        local f = io.open(Paths.log_path("playing.txt"), "w")
        if f then f:write(os.date("%Y-%m-%d %H:%M:%S"), "\n"); f:close() end
    end
    maintOffAt = maintOffAt or (os.time() + 3)
    if os.time() < maintOffAt then return end
    maintOffPending, maintOffAt, maintSince, maintSteps, maintPlaying = false, nil, nil, nil, false
    pcall(Overlay.maint, nil)
    pcall(show_maint, false)
end
local fe_frame_beat
do
    local n = 0
    fe_frame_beat = function()
        if not IS_LINUX then return end
        n = n + 1
        if n < 30 then return end
        n = 0
        local f = io.open(fast_path("frame_beat.txt"), "w")
        if f then f:write(tostring(emu.framecount()), "\n"); f:close() end
    end
end
local fe_save_now
do
    local nextLook = 0
    fe_save_now = timed("frame end: save now", function()
        local now = os.time()
        if now < nextLook then return end
        nextLook = now + 2
        local req = Paths.log_path("save_now.txt")
        local f = io.open(req, "r")
        if not f then return end
        f:close()
        if lastWrite == now then return end
        os.remove(req)
        autosave_now()
        local d = io.open(Paths.log_path("save_done.txt"), "w")
        if d then d:write(os.date("%Y-%m-%d %H:%M:%S"), "\n"); d:close() end
    end)
end
local watchOK, watch = pcall(require, "data.position_watch")
local okFB, FrameBudget = pcall(require, "data.frame_budget")
if not okFB then FrameBudget = nil end
pcall(event.onframeend, function()
    -- (each job timed: a long one is named in logs/late_frames.txt)
    local t0 = os.clock()
    local begun = t0
    local function timedJob(name)
        local t = os.clock()
        if FrameBudget and FrameBudget.part then FrameBudget.part("frame end: " .. name, t - t0) end
        t0 = t
    end
    if watchOK then pcall(watch.tick, running) end
    timedJob("position watch")
    pcall(fe_backup)
    pcall(fe_save_now)
    timedJob("save")
    pcall(collectgarbage, "step", 0)       -- (the cleanup a little every frame - above)
    timedJob("cleanup")
    pcall(fe_frame_beat)
    pcall(fe_maint_inbox)
    timedJob("small jobs")
    pcall(fe_relays)
    timedJob("relays")
    pcall(fe_chat)
    timedJob("chat")
    pcall(fe_daily)
    timedJob("daily log")
    pcall(fe_runtime)
    timedJob("runtime")
    pcall(fe_live, emu.getsystemid() ~= "NULL", running)
    timedJob("live view")
    pcall(fe_place)
    timedJob("place")
    -- (always - not only while the bot runs: the page shows this run's
    -- numbers, the clock and the place as soon as the launcher's open,
    -- never what the relay still holds from an earlier session)
    pcall(fe_feed, true)
    timedJob("overlay feed")
    if FrameBudget then FrameBudget.frameEnd = t0 - begun end
end, "Play overlay feed")
end

-- What the bot should be doing, for the watchdog (watchdog.ps1 next to
-- start_dev.bat - data/run_state.lua): "idle" now, "running" from Start on
-- with a heartbeat every minute, "stopped" after the Stop button, "closed"
-- when this script is stopped (onexit - it doesn't fire when BizHawk is
-- closed; the watchdog sees that from BizHawk saving its settings). A
-- BizHawk killed, crashed or frozen while it says "running" is started
-- again from the newest autosave, and Start is pressed by itself. Off in tests (LAUNCHER_TEST_KEEP, or
-- LAUNCHER_RUN_STATE = false).
local RunState = require("data.run_state")
local autostartAt = nil
do
    local path = LAUNCHER_RUN_STATE
    if path == nil and not LAUNCHER_TEST_KEEP then path = Paths.log_path("run_state.txt") end
    if path then
        RunState.setup(path, Paths.log_path("autostart.txt"))
        local auto = RunState.take_autostart()
        if auto then
            -- (the watchdog's restart, or start_dev.ps1's normal start: still
            -- "running" - Start in a few seconds, once the ROM and the state
            -- are surely in. Only the watchdog's is an alert.)
            autostartAt = os.time() + 5
            RunState.set("running")
            if auto == "start" then
                pcall(log_line, "(Started with start_dev - starting the bot by itself.)")
            else
                pcall(log_line, "(BizHawk was started again by the watchdog - starting the bot by itself.)")
                pcall(Alerts.red, "watchdog", "BizHawk was started again",
                    "The watchdog found BizHawk gone or frozen while the bot should have been running and started it again from the newest autosave.")
            end
        else
            RunState.set("idle")
        end
        pcall(event.onexit, function() pcall(RunState.set, "closed") end, "autocrystal run state")
        pcall(event.onframeend, function() pcall(RunState.beat) end, "autocrystal heartbeat")
    end
end

-- ------------------------------------------------------------ main loop
local AUTO_RESTART, AUTO_RESTART_MAX = 60, 3600
local autoRestartAt, autoRestarts = nil, 0
local runStartedAt = nil
local loopErrors = 0
local function main_tick()
    if autoRestartAt and not running and os.time() >= autoRestartAt then
        autoRestartAt = nil
        pcall(log_line, "(Starting the bot again by itself.)")
        startRequested = true
    end
    if autostartAt and not running and os.time() >= autostartAt then
        if rom_loaded() then
            autostartAt = nil
            startRequested = true
        elseif os.time() >= autostartAt + 120 then
            autostartAt = nil
            pcall(log_line, "(Starting by itself: no ROM loaded after 2 minutes - not started.)")
        end
    end

    if saveRequested then
        saveRequested = false
        local s, why = read_controls()
        if s then
            Play.save_settings(GuiSettings, s)
            settings = s
            forms.settext(saveLabel, save_discord() or "Saved.")
        else
            forms.settext(saveLabel, why)
        end
    end

    if discordTestRequested then
        -- A test message to the shiny channel: a shiny Gastly with this run's
        -- numbers, "Catching it..." - then 3 seconds later the edit with the
        -- result, as after a real catch. Marked TEST in its footer.
        discordTestRequested = false
        local why = save_discord()
        if why then
            forms.settext(saveLabel, why)
        elseif not discord_on() then
            forms.settext(saveLabel, "Discord: paste the channel's webhook first.")
        else
            local info = discord_info(92, 4, 14, 10, 10, 10, "shiny")
            info.met = math.max(1, info.met or 0)
            info.speciesShinies = math.max(1, info.speciesShinies or 0)
            info.phase = Stats.encountersSinceShiny
            info.since = info.phase
            pcall(function()
                local H = require("data.shiny_history")
                if not H.loaded then H.load() end
                info.phaseSecs = H.entries[1] and (os.time() - H.entries[1].time) or nil
            end)
            info.place = info.place or "Sprout Tower 2F"
            info.time = info.time or "NITE"
            info.footer = "TEST · Send test"   -- (short: card 2 stays as wide as the sprite's, discord_shiny.FOOTER_MAX)
            info.result = {outcome = "pending"}
            local key = "test" .. os.time()
            forms.settext(saveLabel, "Discord test: sending...")
            local r1 = discord_send("send", key, info)
            if r1 == "sent" or r1 == "queued" then
                forms.settext(saveLabel, "Discord test: sent - the result follows in 3 s...")
                for _ = 1, 180 do emu.frameadvance() end
                info.result = {outcome = "caught", balls = {[5] = 3}}
                local r2 = discord_send("edit", key, info)
                forms.settext(saveLabel, "Discord test: sent, then " .. tostring(r2 or "no answer") .. ".")
            else
                forms.settext(saveLabel, "Discord test: " .. tostring(r1 or "the relay (port 5020) didn't answer") .. ".")
            end
        end
    end

    if dailyTestRequested then
        -- A test #daily-log message: today so far, marked TEST in its footer.
        dailyTestRequested = false
        local why = save_discord()
        if why then
            forms.settext(saveLabel, why)
        elseif not daily_on() then
            forms.settext(saveLabel, "Daily log: paste the channel's webhook first.")
        else
            pcall(day_check)
            local okD, json = pcall(function()
                local d = daily_data()
                d.footer = "TEST · today so far"
                return DiscordDaily.build(d)
            end)
            if not okD then
                forms.settext(saveLabel, "Daily log test: " .. tostring(json))
            else
                forms.settext(saveLabel, "Daily log test: sending...")
                local r = DiscordDaily.send_json("dailytest" .. os.time(), json)
                pcall(log_line, "(Discord: daily log test - " .. tostring(r or "the relay didn't answer") .. ".)")
                forms.settext(saveLabel, "Daily log test: " .. tostring(r or "the relay (port 5020) didn't answer") .. ".")
            end
        end
    end

    if goalsRequested then
        -- Read only: the section's goals into the Lua Console (and the last line here).
        goalsRequested = false
        if not rom_loaded() then
            forms.settext(statusLabel, "Open a ROM first (Open ROM).")
        else
            local s = read_controls() or settings
            local okG, err = pcall(Play.show_goals, script_dir .. "modules/", s, function(t) print(t); forms.settext(statusLabel, clip(t)) end)
            if not okG then print("Show goals: " .. tostring(err)); forms.settext(statusLabel, "Couldn't read the goals - see the Lua Console.") end
        end
    end

    if startRequested then
        startRequested = false
        local s, why = read_controls()
        if not s then
            forms.settext(statusLabel, "Settings: " .. why)
        elseif not rom_loaded() then
            forms.settext(statusLabel, "Open a ROM first (Open ROM).")
        else
            Play.save_settings(GuiSettings, s)
            settings = s
            local dwhy = save_discord()
            if dwhy then forms.settext(saveLabel, dwhy) end
            stopRequested = false
            autoRestartAt = nil
            runStartedAt = os.time()
            set_running(true)
            pcall(RunState.set, "running")
            forms.settext(statusLabel, "Starting...")
            forms.settext(progressLabel, "")
            -- (the maintenance card off: the bot is back - gone at once)
            -- (not on Linux: linux/safe_restart.sh switches the card off once
            -- the bot plays and the overlay has its numbers - and this HTTP
            -- call, to a relay not up yet right after a start, is a suspect in
            -- BizHawk's native crash 5 s after a start: 10 of 81 starts,
            -- 2026-12-16..19)
            if not IS_LINUX then pcall(set_maint, nil, true) else maintOffPending = true end
            local Supervisor = require("data.supervisor")
            local Guard = require("data.guard")
            local function run_supervised(s0, h)
                local say0 = h.say
                h.say = function(t) say0(t); pcall(Guard.note, t) end
                local okS, ok, why, summary = pcall(Supervisor.run, {
                    play = function() return Play.run(script_dir .. "modules/", s0, h) end,
                    should_stop = h.should_stop, say = h.say, log = h.log,
                    read8 = function(a) return memory.readbyte(a, "System Bus") end})
                pcall(Guard.stop)        -- (the real frame advance back, however it ended)
                if not okS then error(ok, 0) end
                return ok, why, summary
            end
            local okRun, ok, reason, summary = pcall(run_supervised, s,
                {say = on_say, log = function(t) pcall(log_line, tostring(t)) end,
                 should_stop = function() return stopRequested end, on_encounter = on_encounter, on_walk = on_walk,
                 on_targets = function(ids) pcall(OverlayFeed.set_targets, ids) end, on_joey = on_joey,
                 on_catch_result = on_catch_result,
                 on_done = function(ids) pcall(OverlayFeed.set_done, ids) end,
                 on_phase = function(have, total) pcall(OverlayFeed.set_phase, have, total) end,
                 on_needed = function(list) pcall(OverlayFeed.set_needed, list) end,
                 on_dex = function(d) pcall(OverlayFeed.set_dex, d) end,
                 on_next = function(text) pcall(OverlayFeed.set_next, spaced_map(text)) end,
                 on_stage = function(text) pcall(OverlayFeed.set_stage, text) end,
                 on_money = on_money, on_berries = on_berries,
                 on_money_source = function(src) pcall(OverlayFeed.set_money_source, src) end,
                 -- (the spot it hunts on, kept across a restart: data/hunt.lua)
                 hunt_spot_file = script_dir .. "modules/data/play_hunt_spot.txt"})
            maintOffPending = false              -- (over before it played: the card is the next Start's to switch off)
            pcall(OverlayFeed.set_targets, {})   -- (the run's over: back to "ANY SHINY")
            pcall(OverlayFeed.set_stage, nil)
            set_running(false)
            local byButton = stopRequested
            stopRequested = false
            if byButton then pcall(RunState.set, "stopped") end
            -- (stopped by itself: started again in a while, with a red alert)
            local endedWhy = (not okRun) and ("an error: " .. tostring(ok)) or ((not ok and reason ~= "stopped") and tostring(summary or reason) or nil)
            if endedWhy and not byButton then
                if runStartedAt and os.time() - runStartedAt >= 3600 then autoRestarts = 0 end
                local wait = math.min(AUTO_RESTART_MAX, AUTO_RESTART * 2 ^ autoRestarts)
                autoRestarts = autoRestarts + 1
                autoRestartAt = os.time() + wait
                pcall(log_line, string.format("(The bot stopped by itself - %s. Starting it again in %d s.)", endedWhy, wait))
                pcall(Alerts.red, "stopped" .. autoRestarts, "The bot stopped by itself",
                    string.format("%s\nStarting it again in %d s (try %d).", endedWhy, wait, autoRestarts),
                    nil, {ping = autoRestarts >= 2})
            end
            if not okRun then
                forms.settext(statusLabel, "The bot hit an error - see the Lua Console.")
                print("Play: " .. tostring(ok))      -- (errors: still the Lua Console - and the log file)
                pcall(log_line, "Error: " .. tostring(ok))
                -- (the stream: the maintenance card over the stopped game)
                pcall(set_maint, "a problem, being looked at", true)
            else
                forms.settext(statusLabel, clip(summary or tostring(reason)))
                -- (it stopped by itself - not the Stop button: the card too,
                -- with why in a few words)
                if not ok and reason ~= "stopped" then
                    local why = reason == "shiny" and "a shiny to catch by hand"
                        or reason == "box full" and "the PC boxes are full"
                        or "a problem, being looked at"
                    pcall(set_maint, why, true)
                end
            end
        end
    end
end
while true do
    emu.frameadvance()
    local okTick, errTick = pcall(main_tick)
    if not okTick then
        -- (the test's own end comes through as is)
        if tostring(errTick):find("END OF TEST", 1, true) then error(errTick, 0) end
        loopErrors = loopErrors + 1
        pcall(log_line, "(The launcher's loop hit an error and goes on: " .. tostring(errTick) .. ")")
        pcall(Alerts.red, "looperror", "The launcher's loop hit an error", tostring(errTick) .. "\nIt went on by itself (" .. loopErrors .. " so far).",
            nil, {ping = false})   -- (it went on: quiet - three in an hour ping, data/alerts.lua)
        if running then pcall(set_running, false) end
    end
end
