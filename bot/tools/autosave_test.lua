-- Exercise the launcher's walking scheduler without starting BizHawk.
local f = assert(io.open("bot/launcher.lua", "rb"))
local source = f:read("*a")
f:close()
local code = assert(source:match("(local AUTOSAVE_MINUTES = .-)AutocrystalAutosaveNow = autosave_now"))
local now, writes = 1000, {}
local function save(path)
    writes[#writes + 1] = {now, path}
    return true
end
local env = setmetatable({
    os = {time=function() return now end}, LAUNCHER_AUTOSAVE_DIR="",
    savestate={save=save}, ShinySavestate={save=function(path) save(path); return path end},
    sname="Pidgey", on_say=function() end,
}, {__index=_G})
local encounter = assert(source:match("(local okSave, path = pcall%(ShinySavestate.save.-autosaveAfterShiny = true)"))
local walk, immediate = assert(load(code .. " return on_walk, autosave_now", "autosave", "t", env))()
now = 3000
assert(load(encounter, "encounter", "t", env))()
assert(#writes == 1 and writes[1][1] == now and writes[1][2] == "Pidgey")
immediate()
walk(true)
now = 3010
walk(true, true)
immediate()
walk(true)
now = 3011
walk(false)
assert(#writes == 1)
now = 3012
walk(true)
walk(true)
assert(#writes == 2 and writes[2][2] == "play_autosave_1.State")
now = 3250
walk(true)
assert(#writes == 2)
now = 4812
walk(true)
assert(#writes == 3 and writes[3][2] == "play_autosave_2.State")
print("autosave spacing OK")
