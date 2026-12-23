package.path = "bot/modules/?.lua;" .. package.path
local dir = (os.getenv("TEMP") or "/tmp") .. "/"
local base = dir .. "draw_" .. math.random(10000000) .. "_"
local Nick = require("data.nickname")
Nick.FILE, Nick.USED_FILE = base .. "pending", base .. "used"
local function reload()
    package.loaded["data.name_draw"] = nil
    local d = require("data.name_draw")
    d.FILE = base .. "entries"
    return d
end
local d = reload()
for _, raw in ipairs({"", "123", "F.u C-k", "5H1T", "p0rn", "s3x", "4rsch", "@rsch", "nu77e"}) do
    assert(not d.add("one", "Viewer", raw))
end
for _, raw in ipairs({"Scunthorpe", "Hancock", "Peacock", "Dickens", "Essex", "Sussex",
                     "Sextet", "Push It", "Mass Exodus"}) do
    local ok, why = d.add("one", "Viewer", raw)
    assert(ok or why == "long", raw)      -- (past the word filter: only its length may stop it)
end
for _, raw in ipairs({"Sh!t", "D!ck", "Fu(k", "Fu[k", "D|ck", "hitler", "nazi", "nigga",
                     "fag", "rape", "anal", "penis", "tits", "cum", "retard", "fvck", "phuck",
                     "titten", "votze", "wixxer", "schlampe", "spast", "neger", "missgeburt",
                     "Nice-Dickhead", "ass", "tit", string.rep("x", 50) .. " shit"}) do
    assert(not d.add("one", "Viewer", raw), raw)
end
assert(d.safe_display("[]()*_|~`<>{}@everyone@here Ash") == "Ash")
assert(d.safe_display("[]") == "a viewer")
assert(d.safe_display(string.rep("x", 40) .. " Sh!t") == "a viewer")
local star = utf8.char(0x2605)
assert(d.safe_display(star:rep(31)) == star:rep(30))
assert(d.add("one", "D!ck", "Ash"))
assert(os.rename(d.FILE, d.FILE .. ".bak"))
d = reload()
assert(d.count() == 1)
assert(d.add("two", "Viewer", "Leaf"))
assert(io.open(d.FILE .. ".bak", "w")):close()
assert(d.add("two", "Viewer", "Oak"))
assert(not io.open(d.FILE .. ".bak"))
d = reload()
assert(d.count() == 2)
assert(d.draw())
assert(d.add("one", "First", "Ash"))
local added, why = d.add("one", "Second", "  Dan2iel!abcd")
assert(not added and why == "long" and d.count() == 1)      -- (11 letters: refused, the entry before stays)
assert(d.add("one", "Second", "  Dan2iel!abc "))
d = reload()
assert(d.count() == 1)
local win, n = d.draw()
assert(n == 1 and win.name == "Daniel!abc" and win.display == "Second")
d = reload()
assert(d.count() == 0 and not d.draw())
math.randomseed(42)
local heads = 0
for i = 1, 200 do
    assert(d.add("a", "A", "A") and d.add("b", "B", "B"))
    if d.draw().id == "a" then heads = heads + 1 end
end
assert(heads > 70 and heads < 130)

local chat = require("data.chat")
local t = math.random(100000000, 900000000)
local inbox = base .. "inbox"
local function write(path, text)
    local f = assert(io.open(path, "a"))
    assert(f:write(text))
    f:close()
end
chat.setup{file=inbox, now=function() return t end, every=1}
chat.tick()
local function send(raw)
    write(inbox, t .. "\ta\tm\tnickname\tViewer A\t" .. raw .. "\n")
    chat.tick()
end
send("Off")
assert(d.count() == 0 and not chat.INFO.commands():find("!name"))
Nick.ENABLED = true
local function check(seq, expected)
    local path = dir .. "chat_reply_" .. t .. "_" .. seq .. ".txt"
    local f = assert(io.open(path))
    assert(f:read("a") == expected)
    f:close()
    os.remove(path)
end
assert(chat.INFO.commands():find("!nickname !nicknamepool"))
do
    local at = os.time() - 3 * 3600 - 60
    local st = {shinies = 11, recent_shinies = {{time = at, species = 167, atk = 10, def = 10, spe = 10, spc = 10}},
        history = {{time = at, species = 167, took = 3038}, {time = 1, species = 74, took = 162}}}
    local tail = "{clipof " .. at .. "}"
    local who = (PokemonNames and PokemonNames[167]) or "#167"
    assert(chat.INFO.shinies(st) == "Last shiny: " .. who .. " (DVs 10/10/10/10), 3h ago after 3,038 encounters, 11 shinies total." .. tail)
    st.history, st.recent_shinies[1].atk, st.shinies = nil, nil, 1
    assert(chat.INFO.shinies(st) == "Last shiny: " .. who .. ", 3h ago, 1 shiny total." .. tail)
    assert(chat.INFO.shinies({}) == "No shiny yet this run - it's coming.")
end
assert(chat.appearance("Spearow", true) == "A SHINY Spearow appeared! Trying to catch it...")
assert(chat.appearance("Rattata", false) == "A SHINY Rattata appeared - not needed anymore, moving on.")
send("")
check(1, chat.INFO.nickname())
-- The first name is confirmed at once; more within 20 s wait for one answer.
send("Cosmic")
check(2, "@Viewer A Cosmic is in the pool for the next shiny - 1 entry now.")
send("Cosmic")
send("Daniel")
send("Sh!t")
send("Sh!t")
check(3, "@Viewer A that name can't be used - try another one.")
assert(chat.INFO.nicknamepool() == "Names for the next shiny (1): Daniel - type !nickname <name> to join.")
write(inbox, t .. "\tb\t\tnickname\t@b\tNova\n" .. t .. "\tc\t\tnickname\tc\tDidi\n")
chat.tick()
t = t + 20
chat.tick()
check(4, "@Viewer A Daniel, @b Nova, @c Didi are in the pool - 3 entries now.")
-- Too long: told so, the entry stays; again only after a minute.
send("SDFSDFSDFDFSDSDF")
send("SDFSDFSDFDFSDSDF")
check(5, "@Viewer A that nickname is too long - 10 letters max. Try a shorter one!")
t = t + 60
send("SDFSDFSDFDFSDSDF")
check(6, "@Viewer A that nickname is too long - 10 letters max. Try a shorter one!")
assert(d.count() == 3 and d.list():find("Daniel", 1, true))
-- The same name again: told it's in already, once a minute (and not right
-- after its own answer: the second "Cosmic" above).
send("Daniel")
send("Daniel")
check(7, "@Viewer A Daniel is already in the pool for the next shiny - 3 entries now.")
-- Different commands at the same moment: all answered; a repeat isn't.
t = t + 60
write(inbox, t .. "\ta\t\tcommands\ta\n" .. t .. "\tb\t\tnicknamepool\tb\n" .. t .. "\tc\t\tcommands\tc\n")
chat.tick()
check(8, chat.INFO.commands())
check(9, chat.INFO.nicknamepool())
assert(not io.open(dir .. "chat_reply_" .. t .. "_10.txt"))
write(inbox, t .. "\ta\t\tshiny\ta\n" .. t .. "\tb\t\tshinies\tb\n")      -- (the same command)
chat.tick()
check(10, chat.INFO.shinies({}))
assert(not io.open(dir .. "chat_reply_" .. t .. "_11.txt"))
write(inbox, t .. "\td\t\tname\td\tOld\n")
chat.tick()
assert(d.count() == 3)
for i = 1, 25 do assert(d.add("id" .. i, "B", "abcdefghij")) end
assert(#d.list() <= 200 and d.list():find("... - type !nickname", 1, true))
assert(d.draw() and reload().count() == 0)
d = reload()
assert(d.add("a", "Viewer A", "Daniel"))
chat.close()
local ram = {[0xD206]=25, [0xD22E]=25, [0xD20C]=0, [0xD20D]=0xaa}
memory = {readbyte=function(a) return ram[a] end}
assert(not Nick.for_catch() and d.count() == 1)
ram[0xD20C], ram[0xD22E] = 0x2a, 132
assert(not Nick.for_catch() and d.count() == 1)
ram[0xD22E] = 25
Nick.ENABLED = false
assert(not Nick.for_catch() and d.count() == 1)
Nick.ENABLED = true
write(Nick.FILE, "123\n")
write(Nick.winner_file(), "123\n")
local rename = os.rename
os.rename = function(from, to)
    if to == Nick.winner_file() then return nil end
    return rename(from, to)
end
assert(not Nick.for_catch() and d.count() == 1)
assert(not io.open(Nick.winner_file() .. ".tmp"))
os.rename = rename
assert(Nick.for_catch() == "Daniel" and d.count() == 0)
os.remove(Nick.FILE)
write(Nick.FILE, "Later\n")
assert(Nick.pending() == "Daniel" and Nick.for_catch() == "Daniel")
assert(Nick.credit("Daniel", "Pikachu") == "Pikachu is now Daniel - named by Viewer A (1 of 1 entries)")
Nick.used("Daniel", 25)
assert(Nick.pending() == "Later")
Nick.used("Later", 25)
assert(d.add("one", "Sh!t", "Ash"))
d = reload()
assert(Nick.for_catch() == "Ash")
assert(Nick.credit("Ash", "Pikachu"):find("named by a viewer"))
Nick.used("Ash", 25)
for _, path in ipairs({inbox, Nick.USED_FILE, d.FILE}) do os.remove(path) end
print("Name draw checks passed")
