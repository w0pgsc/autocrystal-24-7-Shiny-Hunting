-- world.lua (lives in modules/data/)
-- The map of Crystal's world and how to get around it - the route planner
-- under the walker (walker.lua). No emulator calls here: it plans from
-- world_data.lua (every map, built from the pokecrystal disassembly by
-- tools/build_world.py) plus whatever the caller knows right now (which
-- event flags are set, where the people on the current map stand).
--
-- Positions are steps (16x16 pixels), as wXCoord/wYCoord count them; a map
-- is its "group:number" key (wMapGroup:wMapNumber).
--
-- Moving follows the game's own rules (engine/overworld/player_movement.asm,
-- home/map.asm GetMovementPermissions, engine/overworld/tile_events.asm):
--   * a step onto LAND (CollisionPermissionTable) - unless a side wall is in
--     the way: on the tile you stand on (it blocks leaving across that side)
--     or on the next one (blocks entering across its side);
--   * if the step can't be made, a LEDGE you stand on that points this way
--     jumps you two tiles;
--   * a door, staircase, cave or ladder tile with a warp warps you as you
--     step on it; a warp carpet ($70/$76/$78/$7E) as you push on into the
--     edge it points to;
--   * stepping off the map's edge takes you into the map connected there
--     (the connection's offset shifts the other coordinate by 2 x offset).
-- People and things block their tile. Tall grass, scene triggers and the
-- sight lines of trainers not yet beaten cost extra, so routes go round
-- them when that's not far.

local M = {}
-- (a long search lets frames pass - no stutter at 1x; data/frame_budget.lua)
local okBudget, Budget = pcall(require, "data.frame_budget")
if not okBudget then Budget = {check = function() end} end

M.DIRS = {
    Up = {dx = 0, dy = -1}, Down = {dx = 0, dy = 1},
    Left = {dx = -1, dy = 0}, Right = {dx = 1, dy = 0},
}
local DIR_NAMES = {"Up", "Down", "Left", "Right"}
M.DIR_NAMES = DIR_NAMES

-- What each step costs (steps are 1). A warp takes about a second of fading.
M.COST = {
    step = 1, jump = 2, warp = 8,
    turn = 0.15,        -- a change of direction: straight lines over staircases
    -- tall/long grass: a wild battle every so often - about 4% a step on
    -- Johto's routes, a few seconds each (run from): ~1 step's worth, so
    -- 1.5. It was 4: the bot healed in Cherrygrove, 86 steps, over Violet,
    -- 65, from Route 31's far grass
    grass = 1.5,
    scene = 25,         -- a coord_event: may start a cutscene
    trainer = 200,      -- in sight of a trainer not yet beaten
    wanderer = 6,       -- where someone who walks about started out
    lane = 3,
    -- Pacing for wild ones (opts.pacing - the hunt's loop round a grass
    -- patch): the other way round - grass costs nothing extra, and a step
    -- or a jump onto a tile that gives no encounters costs this.
    off_grass = 4,
    -- Cutting a tree on the way (opts.cut): face it, A, YES, the "used
    -- CUT!" text and the animation - a few seconds, ~20 steps' worth. So
    -- a short way round still wins over cutting.
    cut = 20,
    -- Getting on the water (opts.surf): face it, A, YES, the hop - a few
    -- seconds, like a cut; each water step meets wild ones like grass.
    surf = 15,
}

-- CollisionPermissionTable (low nibble: 0 land, 1 water, F wall), as in
-- walk_loop.lua.
local PERM_ROWS = {
    "00 00 00 00 00 00 00 0f 00 00 00 00 00 00 00 0f",
    "00 00 1f 00 00 1f 00 00 00 00 1f 00 00 1f 00 00",
    "01 01 11 00 11 01 01 0f 01 01 11 00 11 01 01 0f",
    "01 01 01 01 01 01 01 01 01 01 01 01 01 01 01 01",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    "00 00 0f 00 00 00 00 00 00 00 0f 00 00 00 00 00",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    "0f 0f 0f 0f 0f 00 00 00 0f 0f 0f 0f 0f 00 00 00",
    "0f 0f 0f 0f 0f 0f 0f 0f 0f 0f 0f 0f 0f 0f 0f 0f",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    "01 01 01 01 01 01 01 01 01 01 01 01 01 01 01 01",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00",
    "00 00 00 00 00 00 00 00 00 00 00 00 00 00 00 0f",
}
local PERM = {}
for row, line in ipairs(PERM_ROWS) do
    local col = 0
    for h in line:gmatch("%x%x") do
        PERM[(row - 1) * 16 + col] = tonumber(h, 16) % 16
        col = col + 1
    end
end
M.PERM = PERM
local LAND, WATER = 0, 1

-- Cut trees: COLL_CUT_TREE $12 (and $1A, which CheckCutTreeTile takes too
-- - no map uses it). A wall, unless the plan may cut (opts.cut: a party
-- Pokemon knows CUT and the Hive Badge is set - TryCutOW's two checks). The
-- tree grows back on every warp, map connection, battle and menu
-- (LoadBlockData), so the data's $12 is what a plan meets: the walker cuts
-- it, or just steps on if it's still cut down.
local CUT_TREE = {[0x12] = true, [0x1A] = true}
-- Whirlpools (COLL_WHIRLPOOL $24, $2C): WATER by permission, but crossed
-- only with the Whirlpool field move - walls for every plan till then.
local WHIRLPOOL = {[0x24] = true, [0x2C] = true}
M.WHIRLPOOL = WHIRLPOOL
-- Ice (COLL_ICE $23, $2B): a step onto it slides on till something stops
-- it - walls for every plan; the story's ice actions cross it (Pryce's gym,
-- the Ice Path - docs/section8_draft.md piece A).
local ICE = {[0x23] = true, [0x2B] = true}
M.ICE = ICE
-- Whirlpool (section 8 on): the HM in the party and the Glacier Badge -
-- M.can_whirlpool set by play. A "whirl" move onto a whirlpool from the
-- water: face it, A, YES ("Want to use / WHIRLPOOL?"), then surf on. It
-- comes back on every map load, like a Cut tree.
M.can_whirlpool = nil
local function whirl_ok(opts)
    if opts and opts.whirl ~= nil then return opts.whirl == true end
    if not M.can_whirlpool then return false end
    local ok, yes = pcall(M.can_whirlpool)
    return ok and yes == true
end
M.whirl_ok = whirl_ok
-- Waterfall (the League section): WATERFALL in the party and the Rising
-- Badge - M.can_waterfall set by play. Surfing below a waterfall ($33) and
-- facing up: a "climb" move to the first tile above that isn't one (A, YES
-- to "Do you want to use / WATERFALL?" - Script_UsedWaterfall carries the
-- player up). Down needs nothing: $33 forces Down (FORCED).
M.can_waterfall = nil
M.WATERFALL_TILE = 0x33
local function falls_ok(opts)
    if opts and opts.falls ~= nil then return opts.falls == true end
    if not M.can_waterfall then return false end
    local ok, yes = pcall(M.can_waterfall)
    return ok and yes == true
end
M.falls_ok = falls_ok
M.CUT_TREE = CUT_TREE
-- Whether the plans may cut trees when the caller doesn't say (opts.cut
-- nil): function() -> true, set by play (party knows CUT + Hive Badge).
-- nil: never - sections 1-2, before Cut, plan as they always did. A call's
-- own opts.cut (true or false) wins.
M.can_cut = nil
local function cut_ok(opts)
    if opts and opts.cut ~= nil then return opts.cut == true end
    if not M.can_cut then return false end
    local ok, yes = pcall(M.can_cut)
    return ok and yes == true
end
M.cut_ok = cut_ok
-- Surf (section 5 on): a party Pokemon knows SURF and the Fog Badge is set
-- (TrySurfOW's checks). Like Cut: M.can_surf set by play; a call's own
-- opts.surf (true or false) wins. Getting on the water from land is its own
-- move ("surf": face it, A, YES to "Want to SURF?" - the game then hops on
-- by itself); water to water is a step, water to land a step off.
M.can_surf = nil
local function surf_ok(opts)
    if opts and opts.surf ~= nil then return opts.surf == true end
    if not M.can_surf then return false end
    local ok, yes = pcall(M.can_surf)
    return ok and yes == true
end
M.surf_ok = surf_ok

-- Tall and long grass (CheckGrassCollision's land ones).
local GRASS = {[0x08] = true, [0x18] = true, [0x14] = true, [0x48] = true, [0x49] = true,
    [0x4A] = true, [0x4B] = true, [0x4C] = true}
M.GRASS = GRASS
-- Warp carpets and the way you push to use one (.EdgeWarps).
local CARPET = {[0x70] = "Down", [0x78] = "Up", [0x76] = "Left", [0x7E] = "Right"}
M.CARPET = CARPET
-- Side walls: on the tile you stand on, low 3 bits -> the sides you can't
-- leave across; on the next tile, the low 3 bits that stop you entering.
local WALL_HERE = {
    [0] = {Right = true}, [1] = {Left = true}, [2] = {Up = true}, [3] = {Down = true},
    [4] = {Right = true, Down = true}, [5] = {Left = true, Down = true},
    [6] = {Right = true, Up = true}, [7] = {Left = true, Up = true},
}
local WALL_NEXT = {
    Down = {[2] = true, [6] = true, [7] = true}, Up = {[3] = true, [4] = true, [5] = true},
    Right = {[1] = true, [5] = true, [7] = true}, Left = {[0] = true, [4] = true, [6] = true},
}
-- Ledges: low 3 bits -> the ways they jump you (.ledge_table).
local LEDGE = {
    [0] = {Right = true}, [1] = {Left = true}, [2] = {Up = true}, [3] = {Down = true},
    [4] = {Right = true, Down = true}, [5] = {Down = true, Left = true},
    [6] = {Up = true, Right = true}, [7] = {Up = true, Left = true},
}
-- Tiles that move you on their own (player_movement.asm .CheckTile): a door,
-- staircase or cave you arrive on walks you a step down (out of the door);
-- conveyor tiles and currents push you their way.
local FORCED = {
    [0x71] = "Down", [0x79] = "Down", [0x7A] = "Down", [0x7B] = "Down",
    [0x41] = "Right", [0x42] = "Left", [0x43] = "Up", [0x44] = "Down",
    [0x50] = "Right", [0x51] = "Left", [0x52] = "Up", [0x53] = "Down",
    [0x30] = "Right", [0x31] = "Left", [0x32] = "Up", [0x33] = "Down",
    [0x38] = "Right", [0x39] = "Left", [0x3A] = "Up", [0x3B] = "Down",
}
M.FORCED = FORCED
-- Where you end up after arriving at (key, x, y): pushed on by forced tiles
-- until one that isn't.
function M.settle(key, x, y)
    for _ = 1, 16 do
        local d = FORCED[M.coll(key, x, y) or -1]
        if not d then break end
        local k2, x2, y2 = M.across(key, x + M.DIRS[d].dx, y + M.DIRS[d].dy)
        if not k2 then break end
        key, x, y = k2, x2, y2
    end
    return key, x, y
end
-- Sprite movements that stay on their tile (everything else walks about).
local function stays(move, rx, ry)
    if rx > 0 or ry > 0 then return false end
    return not (move:find("WALK") or move:find("WANDER"))
end
-- Which way a standing trainer looks (spinning ones look everywhere).
local LOOKS = {STANDING_DOWN = "Down", STANDING_UP = "Up", STANDING_LEFT = "Left", STANDING_RIGHT = "Right"}

M.data = nil
local cache = {}   -- map key -> decoded collision {[y * W + x + 1] = byte}
local reach_cache = {}   -- M.reachable's floods, by flag state (see there)

-- Routes already worked out. trips: from one map to another over the map
-- data alone (no live people) - what the plans made ahead are (the hunt's
-- Center, Joey and next-rotation trips): kept as long as the story state
-- they were made for. routes: everything else - the short ways on one map,
-- the ones round where people stand right now. legs / nolegs: a trip's way
-- on from each map it crosses, and trips with no way, for starts nearby.
local trips, legs, nolegs, edgeCache, flows, flowTick
local known = {order = {}}      -- (each tile's moves, once worked out: M.known_moves)
local routes, pairsCache, spotsCache, unreachable
local union_ids = setmetatable({}, {__mode = "k"})
local function route_cache() return {by = {}, ring = {}, slot = 0} end
function M.load(data)
    routes, pairsCache, spotsCache, unreachable = route_cache(), {}, {}, {}
    M.data = data
    legs, nolegs, edgeCache = {ring = {}}, {}, {order = {}}
    flows, flowTick = {}, 0
    known = {order = {}}
    trips = route_cache()
    cache = {}
    reach_cache = {}
    M.graph = nil   -- (map_graph's links are this data's)
    -- Warps by tile, per map.
    for _, m in pairs(data.maps) do
        m.warpAt = {}
        for i, w in ipairs(m.warps) do m.warpAt[w[1] .. "," .. w[2]] = i end
    end
end

function M.map(key) return M.data.maps[key] end

local function grid(key)
    local g = cache[key]
    if g then return g end
    local m = M.data.maps[key]
    g = {}
    local hex = m.coll
    for i = 1, #hex, 2 do g[#g + 1] = tonumber(hex:sub(i, i + 1), 16) end
    cache[key] = g
    return g
end

-- The collision byte at a step on a map, or nil off it.
function M.coll(key, x, y)
    local m = M.data.maps[key]
    if not m then return nil end
    local W, H = m.w * 2, m.h * 2
    if x < 0 or y < 0 or x >= W or y >= H then return nil end
    return grid(key)[y * W + x + 1]
end

-- Where a step off the map's edge lands: the connected map and the step
-- there - or nil (no connection that way, or past its end).
function M.across(key, x, y)
    local m = M.data.maps[key]
    local W, H = m.w * 2, m.h * 2
    local dir, c
    if y < 0 then dir = "north" elseif y >= H then dir = "south"
    elseif x < 0 then dir = "west" elseif x >= W then dir = "east" else return key, x, y end
    c = m.conn[dir]
    if not c then return nil end
    local to, off = c[1], c[2]
    local t = M.data.maps[to]
    if not t then return nil end
    local nx, ny
    if dir == "north" then nx, ny = x - 2 * off, t.h * 2 - 1
    elseif dir == "south" then nx, ny = x - 2 * off, 0
    elseif dir == "west" then nx, ny = t.w * 2 - 1, y - 2 * off
    else nx, ny = 0, y - 2 * off end
    if nx < 0 or ny < 0 or nx >= t.w * 2 or ny >= t.h * 2 then return nil end
    return to, nx, ny
end

-- The collision byte of a step, following a connection if it's off the map.
function M.tile(key, x, y)
    local k2, x2, y2 = M.across(key, x, y)
    if not k2 then return nil end
    return M.coll(k2, x2, y2), k2, x2, y2
end

-- Where warp i of a map takes you: map key, x, y - or nil (an unknown map,
-- or "back where you came from").
function M.warp_dest(key, i)
    local w = M.data.maps[key].warps[i]
    local to, n = w[3], w[4]
    local t = M.data.maps[to]
    if not t or n < 1 or not t.warps[n] then return nil end
    return to, t.warps[n][1], t.warps[n][2]
end

-- Scene triggers that turn you back until an event flag is set - walls for
-- the planner till then.
-- A gate is an event flag's name, or a function: true while the tile is
-- open.
M.SCENE_IF = {
    Route32 = {["18,8"] = "EVENT_GOT_TOGEPI_EGG_FROM_ELMS_AIDE"},
    -- (Mahogany's Rage Candy seller steps in front of the way east (Route
    -- 44) until the Radio Tower takeover - std_scripts.asm RadioTowerRocketsScript
    -- sets the scene to NOOP and this flag together. The stock-take,
    -- 2026-12-05: a walk to Dark Cave planned through here and was sent back.)
    MahoganyTown = {["19,8"] = "EVENT_MAHOGANY_TOWN_POKEFAN_M_BLOCKS_EAST", ["19,9"] = "EVENT_MAHOGANY_TOWN_POKEFAN_M_BLOCKS_EAST"},
}
-- Tiles that are always walls for the planner though the map data says
-- floor: Morty's gym's pit at 6,4 has no warp_event (a fall the data can't
-- see - docs/section4_draft.md piece G).
M.WALLS = {
    EcruteakGym = {["6,4"] = true},
    -- (Cycling Road, Route 17: downhill - every step pushes you on south, on
    -- the bike - the walker stuck at 9,53 on a walk to Viridian, the
    -- stock-take 2026-12-07. Never planned through: Route 16's way south
    -- and the Route 18 gate's bike check. Its Pokemon are on 16 and 18.)
    Route16 = {["4,17"] = true, ["5,17"] = true, ["6,17"] = true, ["7,17"] = true, ["8,17"] = true, ["9,17"] = true},
    Route17Route18Gate = {["5,4"] = true, ["5,5"] = true},
}
-- Walls until a flag is set (docs/section7_draft.md piece D): Route 43's
-- toll gate takes ¥1000 on every pass until the Rocket Hideout is cleared
-- (Route43.asm's NEWMAP callback re-arms Route43Gate's shakedown) - the way
-- round it (the grass or water lane west) instead.
-- Walls once a flag is set: the Elite Four rooms' entrances, walled behind
-- you as you come in (changeblock 4, 14, $2a - Lance's 4, 22, $34) with
-- EVENT_<X>S_ROOM_ENTRANCE_CLOSED. The 2x2 block's four tiles.
local function e4_entrance(flagName, y)
    return {["4," .. y] = flagName, ["5," .. y] = flagName, ["4," .. (y + 1)] = flagName, ["5," .. (y + 1)] = flagName}
end
M.WALLS_IF = {
    WillsRoom = e4_entrance("EVENT_WILLS_ROOM_ENTRANCE_CLOSED", 14),
    KogasRoom = e4_entrance("EVENT_KOGAS_ROOM_ENTRANCE_CLOSED", 14),
    BrunosRoom = e4_entrance("EVENT_BRUNOS_ROOM_ENTRANCE_CLOSED", 14),
    KarensRoom = e4_entrance("EVENT_KARENS_ROOM_ENTRANCE_CLOSED", 14),
    LancesRoom = e4_entrance("EVENT_LANCES_ROOM_ENTRANCE_CLOSED", 22),
}
M.WALLS_UNTIL = {
    Route43 = {["17,31"] = "EVENT_CLEARED_ROCKET_HIDEOUT", ["18,31"] = "EVENT_CLEARED_ROCKET_HIDEOUT",
        ["17,35"] = "EVENT_CLEARED_ROCKET_HIDEOUT"},
    -- (the Underground's basement door: locked - its TILES callback - till the
    -- Basement Key's used; docs/section8_draft.md piece D)
    GoldenrodUnderground = {["18,6"] = "EVENT_USED_BASEMENT_KEY"},
    -- (Route 19, south of Fuchsia: six rock blocks (Route19.asm's TILES
    -- callback) till Route 20 is first entered from the Cinnabar side
    -- (Route20.asm sets EVENT_CINNABAR_ROCKS_CLEARED) - the stock-take,
    -- 2026-12-07: a walk to Viridian planned through and was blocked)
    Route19 = (function()
        local t = {}
        for _, b in ipairs({{6, 6}, {8, 6}, {10, 6}, {12, 8}, {4, 8}, {10, 10}}) do
            for dx = 0, 1 do for dy = 0, 1 do t[(b[1] + dx) .. "," .. (b[2] + dy)] = "EVENT_CINNABAR_ROCKS_CLEARED" end end
        end
        return t
    end)(),
}
-- Wall tiles that are floor once a flag is set (a changeblock the map's TILES
-- callback keeps): the Rocket Hideout's password doors.
M.OPEN_IF = {
    TeamRocketBaseB3F = {["10,9"] = "EVENT_OPENED_DOOR_TO_GIOVANNIS_OFFICE", ["11,9"] = "EVENT_OPENED_DOOR_TO_GIOVANNIS_OFFICE"},
    TeamRocketBaseB2F = {["14,12"] = "EVENT_OPENED_DOOR_TO_ROCKET_HIDEOUT_TRANSMITTER", ["15,12"] = "EVENT_OPENED_DOOR_TO_ROCKET_HIDEOUT_TRANSMITTER"},
    -- (section 8: the Radio Tower's Card Key shutter; Clair's 1F floor where
    -- the 2F boulders fell; the Dept Store B1F box)
    RadioTower3F = {["15,3"] = "EVENT_USED_THE_CARD_KEY_IN_THE_RADIO_TOWER", ["15,4"] = "EVENT_USED_THE_CARD_KEY_IN_THE_RADIO_TOWER",
        ["15,5"] = "EVENT_USED_THE_CARD_KEY_IN_THE_RADIO_TOWER"},
    BlackthornGym1F = {["8,3"] = "EVENT_BOULDER_IN_BLACKTHORN_GYM_1", ["2,5"] = "EVENT_BOULDER_IN_BLACKTHORN_GYM_2",
        ["8,7"] = "EVENT_BOULDER_IN_BLACKTHORN_GYM_3"},
    GoldenrodDeptStoreB1F = {["16,4"] = "EVENT_RECEIVED_CARD_KEY", ["17,4"] = "EVENT_RECEIVED_CARD_KEY"},
    -- (the Elite Four rooms' exit doors: wall in the map data, opened by
    -- the win - changeblock 4, 2, $16 + EVENT_<X>S_ROOM_EXIT_OPEN; a warp
    -- then too - M.WARP_FORCE. docs/section9_draft.md piece D)
    WillsRoom = {["4,2"] = "EVENT_WILLS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_WILLS_ROOM_EXIT_OPEN"},
    KogasRoom = {["4,2"] = "EVENT_KOGAS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_KOGAS_ROOM_EXIT_OPEN"},
    BrunosRoom = {["4,2"] = "EVENT_BRUNOS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_BRUNOS_ROOM_EXIT_OPEN"},
    KarensRoom = {["4,2"] = "EVENT_KARENS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_KARENS_ROOM_EXIT_OPEN"},
}
-- Floor tiles with a warp_event that are a warp once a flag is set (the
-- stairs a changeblock puts there): Mahogany Mart's to the Hideout.
M.WARP_FORCE = {
    MahoganyMart1F = {["7,3"] = "EVENT_UNCOVERED_STAIRCASE_IN_MAHOGANY_MART"},
    WillsRoom = {["4,2"] = "EVENT_WILLS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_WILLS_ROOM_EXIT_OPEN"},
    KogasRoom = {["4,2"] = "EVENT_KOGAS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_KOGAS_ROOM_EXIT_OPEN"},
    BrunosRoom = {["4,2"] = "EVENT_BRUNOS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_BRUNOS_ROOM_EXIT_OPEN"},
    KarensRoom = {["4,2"] = "EVENT_KARENS_ROOM_EXIT_OPEN", ["5,2"] = "EVENT_KARENS_ROOM_EXIT_OPEN"},
}
local function gate_open(gate, flag)
    if type(gate) == "function" then return gate(flag) == true end
    return flag(gate)
end
M.gate_open = gate_open

-- Extra cost and blocked steps on a map, for this plan: people and things
-- (shown ones - flag(name) says whether an event flag is set), trainers'
-- sight lines, scene triggers. live = {["x,y"] = true} replaces the
-- objects with where they really stand (the current map, read from RAM).
local function costs_for(key, opts)
    local m = M.data.maps[key]
    local block, extra = {}, {}
    local flag = opts.flag or function() return false end
    local function add(x, y, c) local k = x .. "," .. y; extra[k] = (extra[k] or 0) + c end
    local live = opts.live and opts.live[key]
    if live then
        for k in pairs(live) do block[k] = true end
    end
    -- (opts.block = {[key] = {["x,y"] = true}}: more walls, the people kept -
    -- a scene trigger the walker found sending it back, a Cut tree that
    -- wouldn't come down: no "cut" move onto it either, M.moves)
    for k in pairs(opts.block and opts.block[key] or {}) do block[k] = true end
    for k in pairs(M.WALLS[m.name] or {}) do block[k] = true end
    for k, f in pairs(M.WALLS_UNTIL[m.name] or {}) do if not flag(f) then block[k] = true end end
    for k, f in pairs(M.WALLS_IF[m.name] or {}) do if flag(f) then block[k] = true end end
    for _, o in ipairs(m.objs) do
        local x, y, sprite, move, rx, ry, otype, sight, _, hide, beat =
            o[1], o[2], o[3], o[4], o[5], o[6], o[7], o[8], o[9], o[10], o[11]
        local shown = hide == "-1" or not flag(hide)
        -- (a big sprite - Vermilion's Snorlax, BIGDOLLSYM - stands on 2x2
        -- tiles from x,y: all four are walls. One tile only, the Gold run
        -- walked into 35,9 and went round via Route 11 for good, 2026-12-13)
        if shown and (move == "BIGDOLLSYM" or tostring(sprite):find("^BIG_")) then
            for dy = 0, 1 do for dx = 0, 1 do block[(x + dx) .. "," .. (y + dy)] = true end end
        end
        if shown then
            if not live then
                if stays(move, rx, ry) then block[x .. "," .. y] = true
                else add(x, y, M.COST.wanderer) end
            end
            -- (where they walk: a little extra on each tile of the lane or
            -- box - also when where they stand now is known: they move)
            if not stays(move, rx, ry) then
                local lx = (move:find("UP_DOWN") and 0) or rx
                local ly = (move:find("LEFT_RIGHT") and 0) or ry
                for dy = -ly, ly do
                    for dx = -lx, lx do
                        if dx ~= 0 or dy ~= 0 then add(x + dx, y + dy, M.COST.lane) end
                    end
                end
            end
            if otype == "TRAINER" and sight > 0 and beat ~= "" and not flag(beat) and not opts.trainers then
                local dirs = LOOKS[move] and {LOOKS[move]} or DIR_NAMES
                for _, d in ipairs(dirs) do
                    local v = M.DIRS[d]
                    for s = 1, sight do
                        local c = M.coll(key, x + v.dx * s, y + v.dy * s)
                        if c == nil or PERM[c] ~= LAND then break end
                        add(x + v.dx * s, y + v.dy * s, M.COST.trainer)
                    end
                end
            end
        end
    end
    for _, c in ipairs(m.coords) do
        -- (a trigger that sends you back until the story moves on: a wall
        -- till then - M.SCENE_IF)
        local gate = M.SCENE_IF[m.name] and M.SCENE_IF[m.name][c[1] .. "," .. c[2]]
        if gate and not gate_open(gate, flag) then block[c[1] .. "," .. c[2]] = true
        else add(c[1], c[2], M.COST.scene) end
    end
    return block, extra
end

-- Tiles on a map someone stands on for good (people, things that don't
-- walk about): {["x,y"] = true}. flag(name): event flags (who's shown).
function M.blocked(key, flag)
    local block = costs_for(key, {flag = flag})
    return block
end

-- Tiles to keep off when pacing about: a cutscene's trigger, or in sight
-- of a trainer not yet beaten. {["x,y"] = true}.
function M.avoid(key, flag)
    local _, extra = costs_for(key, {flag = flag})
    local out = {}
    for k, c in pairs(extra) do if c >= M.COST.scene then out[k] = true end end
    return out
end

-- Where to pace for wild Pokemon on a map: two neighbouring tiles that give
-- encounters (tall grass; any plain floor in a cave or tower), nobody
-- standing on either, both reachable from `here` ({map, x, y, face}). The
-- nearest to `near` ({x, y}) if given, else to where we are (on that map),
-- else to the map's entrances - never the first in reading order (in the
-- game: a cave's outer edge, outside its walls; a sage standing on the
-- pair in Sprout Tower - the bot paced into him, 2026-11-08).
-- {x1, y1, x2, y2} or nil. opts.cut: as M.route's (nil: M.can_cut).
-- opts.water: on the water instead (Surf - section 5 on): plain water
-- tiles (CheckGrassCollision's water: $28, $29), not whirlpools/waterfalls/
-- currents, and never on a map's edge row or column (a surf start across a
-- connection doesn't load the map - overworld.asm UsedSurfScript's BUG).
M.WATER_WILD = {[0x28] = true, [0x29] = true}
local function stamp()
    local hash = memory and memory.hash_region
    if not hash then return end
    local flags, johto = 0xDA72, 0xD857
    local state = package.loaded["data.game_state"]
    if state and state.gs_where then
        flags, johto = state.gs_where(flags), state.gs_where(johto)
        if not flags or not johto then return end
    end
    local a, events = pcall(hash, flags - 0xC000, 0x100, "WRAM")
    local b, badges = pcall(hash, johto - 0xC000, 2, "WRAM")
    if a and b and events and badges then
        return table.concat({events, badges}, "|")
    end
end

M.route_stamp = stamp

local function signature(v)
    if type(v) == "string" then return string.format("%q", v) end
    if type(v) ~= "table" then return tostring(v) end
    local fields = {}
    for k, value in pairs(v) do
        fields[#fields + 1] = signature(k) .. "=" .. signature(value)
    end
    table.sort(fields)
    return "{" .. table.concat(fields, ",") .. "}"
end

local function copy(v)
    if type(v) ~= "table" then return v end
    local out = {}
    for k, value in pairs(v) do
        -- (a route's few hundred moves are copied in a moment: a look at
        -- the clock only in the long lists)
        if type(k) == "number" and k % 1024 == 0 then Budget.check() end
        out[k] = copy(value)
    end
    return out
end

-- The stamp covers event flags, but story callbacks can change independently.
local function gate_signature(flag)
    local bits = {}
    for i, gates in ipairs({M.SCENE_IF, M.WARP_IF, M.WARP_FORCE, M.OPEN_IF, M.WALLS_UNTIL, M.WALLS_IF}) do
        for name, tiles in pairs(gates) do
            for tile, gate in pairs(tiles) do
                if type(gate) == "function" then
                    local ok, open = pcall(gate_open, gate, flag)
                    bits[#bits + 1] = i .. ":" .. name .. ":" .. tile .. "=" ..
                        (not ok and "?" or open and "1" or "0")
                end
            end
        end
    end
    table.sort(bits)
    return table.concat(bits, "|")
end

-- FIFO ring.
local function memo(cache, key, max_age, compute, ...)
    local hit = cache[key]
    if hit and (not max_age or os.time() - hit.time <= max_age) then
        return copy(hit.value), hit.reason
    end
    local value, reason = compute(...)
    if not value and reason == "gave up (searched too far)" then return nil, reason end
    local slot = (cache.slot or 0) % 400 + 1
    local old = cache[slot]
    if old and cache[old.key] == old then cache[old.key] = nil end
    local entry = {key = key, time = os.time(), value = copy(value), reason = reason}
    cache[slot], cache[key], cache.slot = entry, entry, slot
    return value, reason
end

-- A route cache: [what was asked][start tile][the way faced] = the answer.
-- FIFO ring of 400.
local function cached_route(cache, suffix, tile, face, max_age, anyFace)
    local tiles = cache.by[suffix]
    local faces = tiles and tiles[tile]
    if not faces then return nil end
    local hit = faces[face or ""]
    -- (planned facing another way: the same way - the way one faces costs a
    -- turn at most, and a plan made ahead can't know it)
    if not hit and anyFace then
        for _, f in ipairs({"Up", "Down", "Left", "Right", ""}) do
            if faces[f] then hit = faces[f]; break end
        end
    end
    if hit and (not max_age or os.time() - hit.time <= max_age) then return hit end
end
local function keep_route(cache, suffix, tile, face, value, reason)
    -- (the copy first: a long one takes frames in a background plan, and
    -- the ring's slot must not be another plan's meanwhile)
    local entry = {suffix = suffix, tile = tile, face = face or "", time = os.time(), value = copy(value), reason = reason}
    local slot = cache.slot % 400 + 1
    local old = cache.ring[slot]
    if old then
        local tiles = cache.by[old.suffix]
        local faces = tiles and tiles[old.tile]
        if faces and faces[old.face] == old then
            faces[old.face] = nil
            if not next(faces) then
                tiles[old.tile] = nil
                if not next(tiles) then cache.by[old.suffix] = nil end
            end
        end
    end
    cache.ring[slot], cache.slot = entry, slot
    local tiles = cache.by[suffix]
    if not tiles then tiles = {}; cache.by[suffix] = tiles end
    local faces = tiles[tile]
    if not faces then faces = {}; tiles[tile] = faces end
    faces[entry.face] = entry
end

local function find_pair(key, here, flag, near, opts)
    local water = opts and opts.water
    local ro = {flag = flag, cut = opts and opts.cut, surf = water or nil}
    local m = M.data.maps[key]
    local cave = m.env == "CAVE" or m.env == "DUNGEON"
    local block = M.blocked(key, flag)
    local W2, H2 = m.w * 2, m.h * 2
    local function wild(x, y)
        if block[x .. "," .. y] then return false end
        local c = M.coll(key, x, y)
        if water then
            return c ~= nil and M.WATER_WILD[c] == true and x > 0 and y > 0 and x < W2 - 1 and y < H2 - 1
        end
        return c ~= nil and (M.GRASS[c] or (cave and c == 0x00))
    end
    local spots = {}
    for y = 0, m.h * 2 - 1 do
        Budget.check()      -- (a row at a time: a cave's whole floor counts - thousands of tiles)
        for x = 0, m.w * 2 - 1 do
            if wild(x, y) then
                if wild(x + 1, y) then spots[#spots + 1] = {x, y, x + 1, y} end
                if wild(x, y + 1) then spots[#spots + 1] = {x, y, x, y + 1} end
            end
        end
    end
    local anchors, arrival = {}
    if near then anchors = {near}
    elseif here and here.map == key then anchors = {{here.x, here.y}}
    elseif here and #spots > 0 then
        -- (from another map: near where the walk there gets in - not just
        -- any entrance: Dark Cave's back one, at the top of Route 46, made
        -- it plan the long way round via Route 45, 2026-11-13)
        local tiles = {}
        for _, s in ipairs(spots) do tiles[#tiles + 1] = {s[1], s[2]} end
        local path = M.route(here, {map = key, tiles = tiles}, ro)
        local last = path and path[#path]
        if last and last.map == key then
            arrival = last
            anchors = {{last.x, last.y}}
        end
    end
    if #anchors == 0 then for _, w in ipairs(m.warps or {}) do anchors[#anchors + 1] = {w[1], w[2]} end end
    if #anchors == 0 then anchors = {{0, 0}} end
    -- (each spot's distance worked out once - the sort used to work it out
    -- again at every comparison: in Dark Cave, thousands of floor spots,
    -- 60 ms in one go after every battle; 2026-12-19, the stream's hitches)
    for i, sp in ipairs(spots) do
        if i % 256 == 0 then Budget.check() end
        local b = 1e9
        for _, a in ipairs(anchors) do b = math.min(b, math.abs(sp[1] - a[1]) + math.abs(sp[2] - a[2])) end
        sp.d, sp.o, sp.i = b, sp[2] * 1000 + sp[1], i
    end
    -- (the nearest 25 only, in the same order a full sort gave - by
    -- distance, then row and column - without sorting thousands: grouped
    -- by distance, a whole number)
    local byD, maxD = {}, -1
    for i, sp in ipairs(spots) do
        if i % 512 == 0 then Budget.check() end
        local g = byD[sp.d]
        if not g then g = {}; byD[sp.d] = g; if sp.d > maxD then maxD = sp.d end end
        g[#g + 1] = sp
    end
    local nearest = {}
    for d = 0, maxD do
        local g = byD[d]
        if g then
            table.sort(g, function(a, b) if a.o ~= b.o then return a.o < b.o end; return a.i < b.i end)
            for _, sp in ipairs(g) do
                nearest[#nearest + 1] = sp
                if #nearest >= 25 then break end
            end
            if #nearest >= 25 then break end
        end
    end
    for i = 1, #nearest do
        local s = nearest[i]
        -- The entrance search already proved this tile reachable.
        local ok = not here or (arrival and arrival.x == s[1] and arrival.y == s[2]) or M.route(here, {map = key, x = s[1], y = s[2]}, ro)
        -- (the pair's second tile one move away: that move says yes at once -
        -- a search said the same after up to 3,400 tiles when the move was
        -- in an unbeaten trainer's sight, ~2 s standing on Route 30,
        -- 2026-12-19; only "is there a way" is asked here)
        local direct = false
        if ok and math.abs(s[1] - s[3]) + math.abs(s[2] - s[4]) <= 2 then
            local costCache = {}
            local function costsOf(k)
                local c = costCache[k]
                if not c then local b, e = costs_for(k, ro); c = {b, e}; costCache[k] = c end
                return c[1], c[2]
            end
            for _, mv in ipairs(M.moves(key, s[1], s[2], costsOf, ro)) do
                if mv.map == key and mv.x == s[3] and mv.y == s[4] then direct = true; break end
            end
        end
        if ok and (direct or M.route({map = key, x = s[1], y = s[2], face = "Down"}, {map = key, x = s[3], y = s[4]}, ro)) then return s end
    end
    return nil
end

function M.pace_pair(key, here, flag, near, opts)
    local state = stamp()
    if not state then return find_pair(key, here, flag, near, opts) end
    -- Facing only affects the entrance route from another map.
    local pos = here and {here.map, here.x, here.y, here.map ~= key and here.face}
    local ro = {cut = opts and opts.cut, surf = opts and opts.water or nil}
    local id = signature({state, key, pos, gate_signature(flag), near, opts,
        cut_ok(ro), surf_ok(ro), whirl_ok(ro), falls_ok(ro)})
    local pair = memo(pairsCache, id, 600, find_pair, key, here, flag, near, opts)
    return pair
end

-- Every move from (key, x, y): {dir, kind, map, x, y, cost}. kind: "step",
-- "jump", "warp" (stepped on a door - or a pit), "carpet" (pushed a warp
-- mat - a step onto the next map across a connection is just a "step"),
-- "pushed" (onto a conveyor), "cut" (cut the tree ahead, then step onto its
-- tile - only with opts.cut). Where a move ends is where you stand once any
-- forced steps are done (M.settle). costsOf(key) -> block, extra.
-- Warps that only work once an event flag is set: the Ruins of Alph
-- chambers' trap doors (3,3 and 4,3) open when the puzzle is solved - till
-- then they're floor, and the Kabuto puzzle's slab is read standing on 3,3.
M.WARP_IF = {
    RuinsOfAlphKabutoChamber = {["3,3"] = "EVENT_SOLVED_KABUTO_PUZZLE", ["4,3"] = "EVENT_SOLVED_KABUTO_PUZZLE"},
    RuinsOfAlphOmanyteChamber = {["3,3"] = "EVENT_SOLVED_OMANYTE_PUZZLE", ["4,3"] = "EVENT_SOLVED_OMANYTE_PUZZLE"},
    RuinsOfAlphAerodactylChamber = {["3,3"] = "EVENT_SOLVED_AERODACTYL_PUZZLE", ["4,3"] = "EVENT_SOLVED_AERODACTYL_PUZZLE"},
    RuinsOfAlphHoOhChamber = {["3,3"] = "EVENT_SOLVED_HO_OH_PUZZLE", ["4,3"] = "EVENT_SOLVED_HO_OH_PUZZLE"},
    -- (the Burned Tower: the map data is the AFTER state - its callbacks put
    -- floor over the hole until the rival's earthquake and over the ladder
    -- until the beasts run; docs/section4_draft.md piece D)
    BurnedTower1F = {["10,9"] = "EVENT_HOLE_IN_BURNED_TOWER", ["7,15"] = "EVENT_RELEASED_THE_BEASTS"},
    BurnedTowerB1F = {["7,15"] = "EVENT_RELEASED_THE_BEASTS"},
}
-- (quick: one tile asked on its own - a pace's single step: no look at
-- the clock. That look let a frame pass before the step whenever the
-- thinking in the background had used the frame's time up: the player
-- stood for a frame at a pace's start.)
function M.moves(key, x, y, costsOf, opts, quick)
    if Budget.phase then Budget.phase.moves = Budget.phase.moves + 1 end
    if not quick then Budget.check() end     -- (one clock read: a frame passes if the bot has thought too long)
    local out = {}
    local S = M.coll(key, x, y)
    if S == nil then return out end
    local hi = S & 0xF0
    local env = M.data.maps[key].env
    for _, d in ipairs(DIR_NAMES) do
        local v = M.DIRS[d]
        -- Side walls.
        local walled = (hi == 0xB0 or hi == 0xC0) and WALL_HERE[S & 7][d]
        local T, k2, x2, y2 = M.tile(key, x + v.dx, y + v.dy)
        -- (a door opened by the story: floor - M.OPEN_IF)
        if T and k2 then
            local open = M.OPEN_IF[M.data.maps[k2].name]
            local g = open and open[x2 .. "," .. y2]
            if g and opts.flag and opts.flag(g) then T = 0x00 end
        end
        if T and not walled and (T & 0xF0 == 0xB0 or T & 0xF0 == 0xC0) and WALL_NEXT[d][T & 7] then walled = true end
        local stepped = false
        -- (a Cut tree ahead and the plan may cut: a "cut" move onto its tile)
        local cutTree = opts.cut and T and CUT_TREE[T]
        -- (whirlpools are water by permission but need Whirlpool - an A-button
        -- field move: walls till that's built; docs/section5_draft.md piece A)
        local swim = opts.surf and T and PERM[T] == WATER and not WHIRLPOOL[T]
        -- (a whirlpool ahead, surfing, and Whirlpool usable: a "whirl" move)
        local whirl = opts.whirl and opts.surf and T and WHIRLPOOL[T] and PERM[S] == WATER
        -- (a waterfall above, surfing, Waterfall usable: a "climb" to its top)
        if opts.falls and opts.surf and d == "Up" and T == M.WATERFALL_TILE and PERM[S] == WATER and not walled then
            local cx, cy, ck = x2, y2, k2
            for _ = 1, 16 do
                local U, uk, ux, uy = M.tile(ck, cx, cy - 1)
                if not U then break end
                cx, cy, ck = ux, uy, uk
                if U ~= M.WATERFALL_TILE then break end
            end
            local C = M.coll(ck, cx, cy)
            if C and C ~= M.WATERFALL_TILE and PERM[C] == WATER then
                stepped = true
                out[#out + 1] = {dir = d, kind = "climb", map = ck, x = cx, y = cy, cost = M.COST.cut + math.abs(cy - y)}
            end
        end
        -- (ice ahead: a "slide" - on over the ice till the next tile stops it
        -- (a wall, someone standing there: stop on the ice) or is floor
        -- (stop on that floor). Same map only. The hunt couldn't leave
        -- Pryce's gym after Douglas with ice as walls, 2026-12-06.)
        if not stepped and T and not walled and ICE[T] and k2 == key and not opts.noslide then
            local block = costsOf(k2)
            if not block[x2 .. "," .. y2] then
                local cx, cy, n = x2, y2, 1
                for _ = 1, 40 do
                    local N, nk, nx, ny = M.tile(key, cx + v.dx, cy + v.dy)
                    if not N or nk ~= key or block[nx .. "," .. ny] or PERM[N] ~= LAND then break end
                    -- (one-sided walls: the tile slid from, or the next one -
                    -- Ice Path 1F's row of $B2 stopped a slide a tile short of
                    -- the plan, 2026-12-06)
                    local C = M.coll(key, cx, cy)
                    if C and (C & 0xF0 == 0xB0 or C & 0xF0 == 0xC0) and WALL_HERE[C & 7][d] then break end
                    if (N & 0xF0 == 0xB0 or N & 0xF0 == 0xC0) and WALL_NEXT[d][N & 7] then break end
                    cx, cy, n = nx, ny, n + 1
                    if not ICE[N] then break end
                end
                if not (cx == x and cy == y) then
                    stepped = true
                    out[#out + 1] = {dir = d, kind = "slide", map = key, x = cx, y = cy, cost = M.COST.step * n}
                end
            end
        end
        if not stepped and T and not walled and ((PERM[T] == LAND and not ICE[T]) or swim or cutTree or whirl) then
            local block, extra = costsOf(k2)
            local tk = x2 .. "," .. y2
            if whirl and not block[tk] then
                stepped = true
                out[#out + 1] = {dir = d, kind = "whirl", map = k2, x = x2, y = y2, cost = M.COST.step + M.COST.cut}
            elseif cutTree and not block[tk] then
                stepped = true
                out[#out + 1] = {dir = d, kind = "cut", map = k2, x = x2, y = y2,
                    cost = M.COST.step + M.COST.cut + (extra[tk] or 0) + (opts.pacing and M.COST.off_grass or 0)}
            elseif not block[tk] then
                stepped = true
                local cost = M.COST.step + (extra[tk] or 0)
                local tenv = M.data.maps[k2].env
                if GRASS[T] or ((tenv == "CAVE" or tenv == "DUNGEON") and PERM[T] == LAND) then
                    if not opts.pacing then cost = cost + M.COST.grass end
                elseif opts.pacing then
                    cost = cost + M.COST.off_grass
                end
                local wi = M.data.maps[k2].warpAt[tk]
                local warps = wi and ((T & 0xF0) == 0x70 and not CARPET[T] or T == 0x60 or T == 0x68)
                local gate = warps and M.WARP_IF[M.data.maps[k2].name]
                gate = gate and gate[tk]
                if gate and not (opts and opts.flag and opts.flag(gate)) then warps = false end
                -- (stairs the story puts on a floor tile - M.WARP_FORCE)
                local wf = wi and M.WARP_FORCE[M.data.maps[k2].name]
                wf = wf and wf[tk]
                if wf and opts and opts.flag and opts.flag(wf) then warps = true end
                if warps then
                    local wk, wx, wy = M.warp_dest(k2, wi)
                    if wk then
                        wk, wx, wy = M.settle(wk, wx, wy)   -- out of the door
                        out[#out + 1] = {dir = d, kind = "warp", map = wk, x = wx, y = wy, cost = cost + M.COST.warp, via = {k2, x2, y2}}
                    end
                elseif FORCED[T] then
                    local fk, fx, fy = M.settle(k2, x2, y2)
                    out[#out + 1] = {dir = d, kind = "pushed", map = fk, x = fx, y = fy, cost = cost + 2}
                elseif PERM[T] == WATER and PERM[S] ~= WATER then
                    -- (onto the water from land: Surf first - never across a
                    -- map connection: the game doesn't load the new map then,
                    -- overworld.asm UsedSurfScript's BUG)
                    if k2 == key then
                        out[#out + 1] = {dir = d, kind = "surf", map = k2, x = x2, y = y2,
                            cost = cost + M.COST.surf + (opts.pacing and 0 or M.COST.grass)}
                    end
                else
                    if PERM[T] == WATER and not opts.pacing then cost = cost + M.COST.grass end
                    out[#out + 1] = {dir = d, kind = "step", map = k2, x = x2, y = y2, cost = cost}
                end
            end
        end
        if not stepped then
            -- A ledge under you that points this way.
            if hi == 0xA0 and LEDGE[S & 7][d] then
                local L, lk, lx, ly = M.tile(key, x + 2 * v.dx, y + 2 * v.dy)
                if L and PERM[L] == LAND then
                    local block, extra = costsOf(lk)
                    local lt = lx .. "," .. ly
                    if not block[lt] then
                        -- (landing on ice: the slide goes on the same way -
                        -- Ice Path B2F's ledge at 8,9 slid on to 8,14, 2026-12-06)
                        if ICE[L] and lk == key and not opts.noslide then
                            for _ = 1, 40 do
                                local N, nk, nx, ny = M.tile(key, lx + v.dx, ly + v.dy)
                                if not N or nk ~= key or block[nx .. "," .. ny] or PERM[N] ~= LAND then break end
                                if (N & 0xF0 == 0xB0 or N & 0xF0 == 0xC0) and WALL_NEXT[d][N & 7] then break end
                                lx, ly = nx, ny
                                if not ICE[N] then break end
                            end
                            lt = lx .. "," .. ly
                        end
                        out[#out + 1] = {dir = d, kind = "jump", map = lk, x = lx, y = ly,
                            cost = M.COST.jump + (extra[lt] or 0) + (opts.pacing and M.COST.off_grass or 0)}
                    end
                end
            -- A carpet under you that points this way, with a warp on it.
            elseif CARPET[S] == d then
                local wi = M.data.maps[key].warpAt[x .. "," .. y]
                if wi then
                    local wk, wx, wy = M.warp_dest(key, wi)
                    if wk then
                        wk, wx, wy = M.settle(wk, wx, wy)
                        out[#out + 1] = {dir = d, kind = "carpet", map = wk, x = wx, y = wy, cost = M.COST.step + M.COST.warp}
                    end
                end
            end
        end
    end
    return out
end

-- Which maps lead to which (warps we can follow, connections), for pruning.
local function map_graph()
    if M.graph then return M.graph end
    local fwd, rev = {}, {}
    local function link(a, b)
        fwd[a] = fwd[a] or {}; fwd[a][b] = true
        rev[b] = rev[b] or {}; rev[b][a] = true
    end
    for key, m in pairs(M.data.maps) do
        for i in ipairs(m.warps) do
            local to = M.warp_dest(key, i)
            if to then link(key, to) end
        end
        for _, c in pairs(m.conn) do if M.data.maps[c[1]] then link(key, c[1]) end end
    end
    M.graph = {fwd = fwd, rev = rev}
    return M.graph
end

-- (the maps' links never change: each map's distances worked out once -
-- every route search asked for two. Callers only read the list.)
local bfsKept = setmetatable({}, {__mode = "k"})
local function bfs(edges, from)
    local kept = bfsKept[edges]
    if not kept then kept = {}; bfsKept[edges] = kept end
    if kept[from] then return kept[from] end
    local dist, queue, head = {[from] = 0}, {from}, 1
    while head <= #queue do
        local a = queue[head]; head = head + 1
        for b in pairs(edges[a] or {}) do
            if not dist[b] then dist[b] = dist[a] + 1; queue[#queue + 1] = b end
        end
    end
    kept[from] = dist
    return dist
end

-- A small binary heap of {cost, ...}.
local function heap_push(h, item)
    h[#h + 1] = item
    local i = #h
    while i > 1 do
        local p = i // 2
        if h[p][1] <= h[i][1] then break end
        h[p], h[i] = h[i], h[p]
        i = p
    end
end
local function heap_pop(h)
    local top = h[1]
    local last = table.remove(h)
    if #h > 0 then
        h[1] = last
        local i = 1
        while true do
            local l, r, s = 2 * i, 2 * i + 1, i
            if l <= #h and h[l][1] < h[s][1] then s = l end
            if r <= #h and h[r][1] < h[s][1] then s = r end
            if s == i then break end
            h[s], h[i] = h[i], h[s]
            i = s
        end
    end
    return top
end

-- The cheapest way from start {map, x, y} to goal: {map, x, y} (that step)
-- or {map, tiles = {{x, y}, ...}} (any of them). opts:
--   flag(name)  -> whether event flag `name` is set (people shown/hidden,
--                  trainers beaten); without it, all unset
--   live        {[mapKey] = {["x,y"] = true}} where people really stand
--   surf        true to cross water too
--   cut         true to cut through Cut trees ("cut" moves), false never;
--               nil: as M.can_cut says (off without it)
--   trainers    true to ignore trainers' sight lines (e.g. to battle them)
--   block       {[mapKey] = {["x,y"] = true}} more walls (the walker's:
--               scene triggers that sent it back, Cut trees that wouldn't cut)
--   slack       how many maps out of the way it may look (default 2)
-- Returns a list of moves (see M.moves) and the total cost - or nil and why.
-- (When the near maps have no way: wider, then every map. Route 46 links
-- straight to Dark Cave - its back entrance, only reached from Route 45's
-- side - so only those two were looked at and the real way round, via
-- Route 31, was never tried: the bot stopped, 2026-11-13)
local route_once
local function route_costs(opts)
    local costCache = {}
    local function costsOf(k)
        local c = costCache[k]
        if not c then
            local t0 = M._stats and os.clock()
            local b, e = costs_for(k, opts); c = {b, e}; costCache[k] = c
            if t0 then M._stats.costT = M._stats.costT + (os.clock() - t0); M._stats.costN = M._stats.costN + 1 end
        end
        return c[1], c[2]
    end
    return costsOf
end

-- Each tile's moves are kept from one search to the next: working them out was most of
-- what a route cost (2,800 tiles for a walk over four maps, and nearly the
-- same ones again after every item picked up). What they depend on: the
-- map data, the options in `sig`, the story's gates on the map and the ones
-- next to it, and those maps' people and scene triggers (costs_for, asked
-- anew for every search). Where one of these changed, only the
-- tiles that look at it are forgotten.
-- known_moves(opts, costsOf) -> f(map, x, y): M.moves' own list - not to be changed.
-- peek: only maps kept already (a look at the whole world would push out
-- the ones the walks use).
M.KNOWN_MAPS = 40           -- (maps kept, per set of options)
M.keep_moves = true         -- (false: every tile looked at anew - the tests compare)
local function gate_bits(key, flag)
    local bits, name = {}, M.data.maps[key].name
    for i, gates in ipairs({M.OPEN_IF, M.WARP_IF, M.WARP_FORCE}) do
        for tile, g in pairs(gates[name] or {}) do bits[#bits + 1] = i .. tile .. (flag and flag(g) and "1" or "0") end
    end
    table.sort(bits)
    return table.concat(bits, " ")
end
-- The tiles whose wall or extra cost isn't the same any more: f(x, y) for each.
local function changed_tiles(old, new, f)
    for i = 1, 2 do
        local a, b = old[i], new[i]
        for k, v in pairs(a) do
            if b[k] ~= v then local x, y = k:match("(-?%d+),(-?%d+)"); f(tonumber(x), tonumber(y)) end
        end
        for k in pairs(b) do
            if a[k] == nil then local x, y = k:match("(-?%d+),(-?%d+)"); f(tonumber(x), tonumber(y)) end
        end
    end
end
local function has_ice(key)
    local m = M.data.maps[key]
    if m.icy == nil then
        m.icy = false
        for _, c in ipairs(grid(key)) do if ICE[c] then m.icy = true; break end end
    end
    return m.icy
end
local function known_moves(opts, costsOf, peek)
    if not M.keep_moves then
        return function(k, x, y) return M.moves(k, x, y, costsOf, opts) end
    end
    local sig = ""
    for _, k in ipairs({"surf", "cut", "whirl", "falls", "noslide", "trainers", "pacing"}) do sig = sig .. (opts[k] and "1" or "0") end
    local maps, looks = {}, 0
    -- (a map with people's real places, and the ones next to it: looked at
    -- anew, those change by the second)
    local function live(key)
        if not opts.live then return false end
        if opts.live[key] then return true end
        for _, c in pairs(M.data.maps[key].conn) do if opts.live[c[1]] then return true end end
        return false
    end
    local function open(key)
        if live(key) or peek and not known[sig .. key] then return false end
        local m = M.data.maps[key]
        local W, H = m.w * 2, m.h * 2
        local now, bits = {{key, costsOf(key)}}, gate_bits(key, opts.flag)
        for _, c in pairs(m.conn) do
            if M.data.maps[c[1]] then
                now[#now + 1] = {c[1], costsOf(c[1])}
                bits = bits .. "|" .. gate_bits(c[1], opts.flag)
            end
        end
        local id = sig .. key
        local e = known[id]
        if not e then
            e = {tiles = {}, version = 0}
            known[id] = e
            known.order[#known.order + 1] = id
            if #known.order > M.KNOWN_MAPS then known[table.remove(known.order, 1)] = nil end
        elseif e.bits ~= bits then
            e.tiles, e.version = {}, e.version + 1
        else
            local all, drop, any = false, e.tiles, false
            for i, c in ipairs(now) do
                local N = M.data.maps[c[1]]
                changed_tiles({e.costs[i][2], e.costs[i][3]}, {c[2], c[3]}, function(x, y)
                    any = true
                    if i > 1 then
                        -- (the next map's: seen from here only at its edge)
                        if x < 2 or y < 2 or x >= N.w * 2 - 2 or y >= N.h * 2 - 2 then all = true end
                    elseif has_ice(key) then all = true
                    else
                        for d = -2, 2 do
                            if x + d >= 0 and x + d < W then drop[y * W + x + d] = nil end
                            drop[(y + d) * W + x] = nil
                        end
                    end
                end)
            end
            if any then e.version = e.version + 1 end
            if all then e.tiles = {} end
        end
        e.costs, e.bits = now, bits
        return {e = e, W = W, tiles = e.tiles, version = e.version}
    end
    return function(key, x, y)
        local mine = maps[key]
        if mine == nil then mine = open(key); maps[key] = mine end
        if not mine then return M.moves(key, x, y, costsOf, opts) end
        local i = y * mine.W + x
        local out = mine.tiles[i]
        if out then
            looks = looks + 1
            if looks % 8 == 0 then Budget.check() end
            return out
        end
        out = M.moves(key, x, y, costsOf, opts)
        -- (frames may have passed: only kept if nothing changed meanwhile)
        if mine.e.version == mine.version then mine.tiles[i] = out end
        return out
    end
end

local function search(start, goal, opts)
    if opts.slack then return route_once(start, goal, opts, opts.slack) end
    local path, why = route_once(start, goal, opts, 2)
    -- (no way with the near maps: is the goal reachable at all? One flood
    -- of every tile reachable from here under the same rules (kept 30 s for
    -- the same options) says so - without it, a goal out of reach meant two
    -- more searches of the whole world, 14-21 s standing still on the
    -- stream, 2026-12-19. The flood has no map limit, so a tile it doesn't
    -- reach no search can reach.)
    if not path and why == "no way there" and not M.reach_from(start, goal, opts) then
        return nil, "no way there"
    end
    for _, s in ipairs({6, math.huge}) do
        if path or why ~= "no way there" then break end
        path, why = route_once(start, goal, opts, s)
    end
    return path, why
end

-- The moves between the tiles of one map under a plan's options, both ways
-- round: out[tile * 4 + way] = the move, rev[tile] = the moves that end on
-- it, leave[where] = the moves that leave the map for that tile of another
-- one (a door is stepped onto from each side). One pass over the map's
-- tiles, for the flows below - made only inside a background plan (it's a
-- whole map's worth of looking).
local WAY = {Up = 0, Down = 1, Left = 2, Right = 3}
local function map_edges(key, opts, lsig)
    local id = key .. "|" .. lsig
    local e = edgeCache[id]
    if e then return e end
    local m = M.data.maps[key]
    local W, H = m.w * 2, m.h * 2
    local g = grid(key)
    local costsOf = route_costs(opts)
    local out, rev, leave = {}, {}, {}
    for y = 0, H - 1 do
        for x = 0, W - 1 do
            local p = PERM[g[y * W + x + 1]]
            if p == LAND or p == WATER then
                local from = (y * W + x) * 4
                for _, mv in ipairs(M.moves(key, x, y, costsOf, opts)) do
                    local s = from + WAY[mv.dir]
                    if mv.map == key then
                        out[s] = mv
                        local to = mv.y * W + mv.x
                        local list = rev[to]
                        if not list then list = {}; rev[to] = list end
                        list[#list + 1] = s
                    else
                        local where = mv.map .. "|" .. mv.x .. "," .. mv.y
                        local list = leave[where]
                        if not list then list = {}; leave[where] = list end
                        list[#list + 1] = {s = s, mv = mv}
                    end
                end
            end
        end
    end
    e = {out = out, rev = rev, leave = leave, W = W}
    local order = edgeCache.order
    order[#order + 1] = id
    edgeCache[id] = e
    if #order > 6 then edgeCache[table.remove(order, 1)] = nil end
    return e
end

-- From every tile of a map to where a known trip leaves it (a leg: its
-- leaving move, then the rest): the cheapest moves, worked out once from
-- the exit backwards - so the trip is there at once from wherever the
-- player stands on that map, without a search. U[tile * 4 + way]: what's
-- left, up to arriving on the next map, when leaving that tile that way;
-- after[...]: the way taken on the next tile; exits[...]: the moves that
-- leave the map for where the leg does. A change of way costs a turn, as
-- in the search.
local function build_flow(key, leg, opts, lsig)
    local E = map_edges(key, opts, lsig)
    local turn = M.COST.turn
    local U, after, exits, open = {}, {}, {}, {}
    local out, follow = leg.path[leg.first], leg.path[leg.first + 1]
    for _, e in ipairs(E.leave[out.map .. "|" .. out.x .. "," .. out.y] or {}) do
        -- (arriving the other way round: the leg's next move turns, or doesn't)
        local c = e.mv.cost
        if follow then c = c + ((e.mv.dir ~= follow.dir) and turn or 0) - ((out.dir ~= follow.dir) and turn or 0) end
        U[e.s], exits[e.s] = c, e.mv
        heap_push(open, {c, e.s})
    end
    local n = 0
    while #open > 0 do
        local cur = heap_pop(open)
        local u, s = cur[1], cur[2]
        if u <= U[s] then
            n = n + 1
            if n % 8 == 0 then Budget.check() end
            local d = s % 4
            for _, ps in ipairs(E.rev[s // 4] or {}) do
                local c = E.out[ps].cost + u + ((ps % 4 ~= d) and turn or 0)
                if c < (U[ps] or math.huge) then
                    U[ps], after[ps] = c, d
                    heap_push(open, {c, ps})
                end
            end
        end
    end
    return {U = U, after = after, exits = exits, edges = E}
end

-- What the flow's way from a tile off the map costs (up to arriving on
-- the next one), and the way it starts - or nil (no way there on this map).
local function flow_cost(flow, x, y, face)
    local t, turn = (y * flow.edges.W + x) * 4, M.COST.turn
    local s, best
    for d = 0, 3 do
        local u = flow.U[t + d]
        if u then
            local c = u + ((face and WAY[face] ~= d) and turn or 0)
            if not best or c < best then best, s = c, t + d end
        end
    end
    return best, s
end
-- Its moves from state s (flow_cost), the one that leaves the map last.
local function flow_path(flow, s)
    local E = flow.edges
    local path = {}
    for _ = 1, 8000 do
        local last = flow.exits[s]
        if last then
            path[#path + 1] = copy(last)
            return path
        end
        local mv = E.out[s]
        if not mv then return nil end
        path[#path + 1] = copy(mv)
        s = (mv.y * E.W + mv.x) * 4 + flow.after[s]
    end
    return nil
end

-- A leg's flow, kept: M.FLOWS of them at most (each a map's worth of
-- numbers - a spot's trips need a dozen or two), the one longest unused
-- dropped; it's made again by the next background plan that wants it.
M.FLOWS = 48
local function keep_flow(leg, flow)
    flowTick = flowTick + 1
    leg.flow, leg.used = flow, flowTick
    flows[#flows + 1] = leg
    if #flows > M.FLOWS then
        local at = 1
        for i = 2, #flows do
            if (flows[i].used or 0) < (flows[at].used or 0) then at = i end
        end
        local old = table.remove(flows, at)
        if old ~= leg then old.flow = nil end
    end
end

-- Every tile of the map that can be walked to from (x, y) without leaving
-- it. (Only inside a background plan: a whole map's worth of looking.)
local function local_reach(key, x, y, opts, lsig)
    local E = map_edges(key, opts, lsig)
    local seen, queue, head = {[y * E.W + x] = true}, {y * E.W + x}, 1
    while head <= #queue do
        local t = queue[head]
        head = head + 1
        if head % 64 == 0 then Budget.check() end
        for d = 0, 3 do
            local mv = E.out[t * 4 + d]
            if mv then
                local to = mv.y * E.W + mv.x
                if not seen[to] then seen[to] = true; queue[#queue + 1] = to end
            end
        end
    end
    return seen
end

-- (for the benchmark and the tests: flows kept, legs known)
function M.plan_stats()
    local n = 0
    for k, list in pairs(legs) do
        if k ~= "ring" and k ~= "slot" and type(list) == "table" then n = n + #list end
    end
    return {flows = #flows, legs = n, trips = #trips.ring, routes = #routes.ring}
end

-- How far from where a trip was planned its way out of the map still counts
-- (steps): the hunt paces within a few tiles of its spot, where its trips
-- are planned from.
M.LEG_NEAR = 24

-- Is the trip from here known without a search: a way out of this map whose
-- flow reaches this tile, or that there's no way at all?
local function trip_ready(start, legKey)
    local key, m = start.map .. legKey, M.data.maps[start.map]
    local none = nolegs[key]
    if none and m and none.reach[start.y * m.w * 2 + start.x]
        and (not none.near or math.abs(start.x - none.x) + math.abs(start.y - none.y) <= M.LEG_NEAR) then
        return true
    end
    for _, leg in ipairs(legs[key] or {}) do
        if leg.flow and math.abs(start.x - leg.x) + math.abs(start.y - leg.y) <= M.LEG_NEAR
            and flow_cost(leg.flow, start.x, start.y, start.face) then return true end
    end
    return false
end

-- One tile over on the same map (a pace): that move alone, when it is cheap.
local function next_tile(start, goal, opts)
    local tile = goal.tiles and goal.tiles[1]
    local x, y = tile and tile[1] or goal.x, tile and tile[2] or goal.y
    if start.map == goal.map and M.data.maps[start.map] and (not goal.tiles or #goal.tiles == 1)
        and (opts.limit or 1) >= 1 and (opts.slack or 0) >= 0
        and math.abs(start.x - x) + math.abs(start.y - y) == 1 then
        local best, cost
        for _, move in ipairs(M.moves(start.map, start.x, start.y, route_costs(opts), opts, true)) do
            if move.kind == "step" and move.map == goal.map and move.x == x and move.y == y then
                local total = move.cost + ((start.face and start.face ~= move.dir) and M.COST.turn or 0)
                if total <= 3 * M.COST.step and (not best or total < cost) then
                    best, cost = move, total
                end
            end
        end
        if best then return {best}, cost end
    end
end

local function optimized_route(start, goal, opts, legKey, lsig)
    -- Keep the rest of a trip from each exit. A different grass tile
    -- only needs the way to the departure square - at once where the
    -- map's flow to it is there, else a local search. Never splice
    -- live obstacles or a different story state.
    if not legKey then return search(start, goal, opts) end
    local key = start.map .. legKey
    local m = M.data.maps[start.map]
    -- (no way from where it was planned, and here is walked to from there:
    -- no way from here either)
    -- (a search that gave up - too far for its limit - says so only for
    -- the tiles near where it started: from further on it may be in reach)
    local none = nolegs[key]
    if none and m and none.reach[start.y * m.w * 2 + start.x]
        and (not none.near or math.abs(start.x - none.x) + math.abs(start.y - none.y) <= M.LEG_NEAR) then
        return nil, none.reason
    end
    -- (the ways out known for this trip, each from where it was planned:
    -- the cheapest whose flow reaches here; with no flow yet - planned on
    -- the spot - a local search to the nearest one's exit, as before)
    local known = legs[key]
    -- (its flow held here: a flow made for the next leg can push it out)
    local best, bestFlow, bestCost, bestState, plain
    for _, leg in ipairs(known or {}) do
        local far = math.abs(start.x - leg.x) + math.abs(start.y - leg.y)
        if far <= M.LEG_NEAR then
            if Budget.worker and leg.flow == nil then
                keep_flow(leg, build_flow(start.map, leg, opts, lsig))
            end
            if leg.flow then
                local c, state = flow_cost(leg.flow, start.x, start.y, start.face)
                if c and (not best or c + leg.rest < bestCost) then best, bestFlow, bestCost, bestState = leg, leg.flow, c + leg.rest, state end
            elseif far <= 8 and not plain then
                plain = leg
            end
        end
    end
    local path, from
    if best then
        flowTick = flowTick + 1
        best.used = flowTick
        path, from = flow_path(bestFlow, bestState), best.first + 1
    elseif plain then
        best, from = plain, plain.first
        path = route_once(start, {map=start.map, x=plain.exitX, y=plain.exitY}, opts, 0)
    end
    if path then
        for i = from, #best.path do
            path[#path + 1] = copy(best.path[i])
        end
        local cost, dir = 0, start.face
        for _, mv in ipairs(path) do
            cost = cost + mv.cost + ((dir and dir ~= mv.dir) and M.COST.turn or 0)
            dir = mv.dir
        end
        return path, cost
    end
    local path, cost = search(start, goal, opts)
    if path then
        local saved = copy(path)
        local entry, prev, seen = start, start, {}
        for i, mv in ipairs(path) do
            if mv.map ~= prev.map then
                -- (a map crossed twice: its first crossing is the one a
                -- start there joins)
                if not seen[prev.map] then
                    seen[prev.map] = true
                    local k = prev.map .. legKey
                    local list = legs[k]
                    if not list then list = {}; legs[k] = list end
                    -- (the same way out as one known: that one, from here now - its flow kept)
                    local same
                    for j, leg in ipairs(list) do
                        if leg.exitX == prev.x and leg.exitY == prev.y and leg.path[leg.first].dir == mv.dir then same = table.remove(list, j); break end
                    end
                    local item = same or {key = k, exitX = prev.x, exitY = prev.y}
                    item.x, item.y, item.first, item.path = entry.x, entry.y, i, saved
                    -- (what the rest costs once on the next map)
                    local rest, dir = 0, mv.dir
                    for j = i + 1, #saved do
                        rest = rest + saved[j].cost + ((dir ~= saved[j].dir) and M.COST.turn or 0)
                        dir = saved[j].dir
                    end
                    item.rest = rest
                    table.insert(list, 1, item)
                    if not same then
                        local slot = (legs.slot or 0) % 256 + 1
                        local old = legs.ring[slot]
                        if old then
                            local ol = legs[old.key]
                            for j, leg in ipairs(ol or {}) do
                                if leg == old then table.remove(ol, j); break end
                            end
                            if ol and #ol == 0 then legs[old.key] = nil end
                        end
                        legs.ring[slot], legs.slot = item, slot
                    end
                    while #list > 4 do table.remove(list) end
                end
                entry = mv
            end
            prev = mv
        end
        nolegs[key] = nil
        -- (planned ahead: the whole map's way to that exit now, so the trip
        -- starts without a search from any tile near here)
        local own = legs[key] and legs[key][1]
        if Budget.worker and own and own.path == saved and own.flow == nil then
            keep_flow(own, build_flow(start.map, own, opts, lsig))
        end
    elseif Budget.worker and m and (cost == "no way there" or cost == "gave up (searched too far)") then
        -- (the tiles first: that takes frames, and the ring below must not
        -- be another plan's meanwhile)
        local item = {key = key, reason = cost, x = start.x, y = start.y, near = cost ~= "no way there",
            reach = local_reach(start.map, start.x, start.y, opts, lsig)}
        local slot = (nolegs.slot or 0) % 64 + 1
        local old = nolegs[slot]
        if old and nolegs[old.key] == old then nolegs[old.key] = nil end
        nolegs[slot], nolegs[key], nolegs.slot = item, item, slot
    end
    return path, cost
end

-- ask = true: only whether the answer is known already (true / false) - no search.
function M.route(start, goal, opts, ask)
    opts = opts or {}
    -- (Cut: the call's opts.cut, else M.can_cut - asked once per plan)
    local cut, surf, whirl, falls = cut_ok(opts), surf_ok(opts), whirl_ok(opts), falls_ok(opts)
    if (opts.cut == true) ~= cut or (opts.surf == true) ~= surf or (opts.whirl == true) ~= whirl or (opts.falls == true) ~= falls then
        local o = {}
        for k, v in pairs(opts) do o[k] = v end
        o.cut, o.surf, o.whirl, o.falls = cut, surf, whirl, falls
        opts = o
    end
    -- (the next tile over: asked at every pace - no key to work out, nothing
    -- to keep)
    if not ask then
        local step, cost = next_tile(start, goal, opts)
        if step then return step, cost end
        -- (a background plan of many walks, all known already: a look at the
        -- clock before each - the answers alone are a millisecond or two)
        if Budget.worker then Budget.check() end
    end
    local state = stamp()
    if not state then
        if ask then return false end
        return search(start, goal, opts)
    end
    -- (what the moves on a map depend on - the flows' own key - then what
    -- was asked)
    local lsig = signature({state, gate_signature(opts.flag), opts.block,
        opts.surf, opts.cut, opts.whirl, opts.falls, opts.trainers, opts.pacing, opts.noslide})
    -- (the goal's tiles in one go: a cave's every floor tile - thousands -
    -- named one by one and sorted was 10 ms and more with no look at the
    -- clock, each time a spot there was planned)
    local tiles = goal.tiles
    if tiles then
        local parts = {}
        for i, t in ipairs(tiles) do parts[i] = t[1] .. "," .. t[2] .. (t[3] and ("," .. tostring(t[3])) or "") end
        tiles = table.concat(parts, ";")
    end
    local suffix = signature({goal.map, goal.x, goal.y, tiles, opts.live, opts.slack, opts.limit}) .. lsig
    local tile = start.map .. "|" .. start.x .. "," .. start.y
    local id = tile .. "|" .. tostring(start.face) .. suffix
    local trip = start.map ~= goal.map and not opts.live
    local legKey = trip and suffix
    -- TM retries are hours apart. Keep definitive static failures separate
    -- from the busy walk cache. Preserve facing, limits and tile lists in id.
    local static = goal.tiles and not opts.live and not opts.block and not opts.slack and not opts.limit
    if static and unreachable[id] then
        if ask then return true end
        return nil, "no way there"
    end
    -- Rematches can be half an hour apart, the next rotation hours. Keep
    -- the walks between maps separately, as long as the story state and
    -- the walls they were planned for hold (both are in the key).
    local cache = trip and trips or routes
    local hit = cached_route(cache, suffix, tile, start.face, not trip and 600 or nil, trip)
    if ask then return hit ~= nil or (legKey and trip_ready(start, legKey)) or false end
    if hit then return copy(hit.value), hit.reason end
    local path, reason = optimized_route(start, goal, opts, legKey, lsig)
    if path or reason ~= "gave up (searched too far)" then
        keep_route(cache, suffix, tile, start.face, path, reason)
    end
    if static and reason == "no way there" and not path then
        local slot = (unreachable.slot or 0) % 400 + 1
        local old = unreachable[slot]
        if old then unreachable[old] = nil end
        unreachable[slot], unreachable[id], unreachable.slot = id, true, slot
    end
    return path, reason
end
local compMemo = nil
local function opts_sig(opts)
    return table.concat({tostring((stamp())), gate_signature(opts.flag), signature(opts.live), signature(opts.block), tostring(opts.surf),
        tostring(opts.cut), tostring(opts.whirl), tostring(opts.falls), tostring(opts.noslide)}, "|")
end
-- Can any goal tile be reached from start at all (opts: M.route's, already
-- with cut/surf/whirl/falls settled)? true/false.
function M.reach_from(start, goal, opts)
    local sig = opts_sig(opts) .. signature({start.map, start.x, start.y})
    local now = os.time()
    local c = compMemo
    local sm = M.data.maps[start.map]
    if not sm then return true end
    local si = start.y * sm.w * 2 + start.x
    if not (c and c.sig == sig and now - c.t <= 30 and c.vis[start.map] and c.vis[start.map][si]) then
        local movesOf = known_moves(opts, route_costs(opts))
        local vis = {}
        local qk, qx, qy, head = {}, {}, {}, 1
        local function push(k, x, y)
            local m = M.data.maps[k]
            if not m then return end
            local v = vis[k]
            if not v then v = {}; vis[k] = v end
            local i = y * m.w * 2 + x
            if v[i] then return end
            v[i] = true
            qk[#qk + 1], qx[#qx + 1], qy[#qy + 1] = k, x, y
        end
        push(start.map, start.x, start.y)
        while head <= #qk do
            local k, x, y = qk[head], qx[head], qy[head]
            head = head + 1
            for _, mv in ipairs(movesOf(k, x, y)) do push(mv.map, mv.x, mv.y) end
        end
        c = {sig = sig, t = now, vis = vis}
        compMemo = c
    end
    local gm = M.data.maps[goal.map]
    local v = gm and c.vis[goal.map]
    if not v then return false end
    for _, t in ipairs(goal.tiles or {{goal.x, goal.y}}) do
        if v[t[2] * gm.w * 2 + t[1]] then return true end
    end
    return false
end
route_once = function(start, goal, opts, slack)
    local goalTiles = {}
    for _, t in ipairs(goal.tiles or {{goal.x, goal.y}}) do goalTiles[t[1] .. "," .. t[2]] = true end
    if not M.data.maps[start.map] then return nil, "unknown map " .. tostring(start.map) end
    if not M.data.maps[goal.map] then return nil, "unknown map " .. tostring(goal.map) end
    -- Only maps on (or near) a shortest chain of maps between the two.
    local g = map_graph()
    local fromStart, toGoal = bfs(g.fwd, start.map), bfs(g.rev, goal.map)
    local best = fromStart[goal.map]
    if not best then return nil, "no way from " .. start.map .. " to " .. goal.map end
    local function allowed(k)
        return fromStart[k] and toGoal[k] and fromStart[k] + toGoal[k] <= best + slack
    end
    local movesOf = known_moves(opts, route_costs(opts))
    local gx, gy = goal.x, goal.y
    if not gx and goal.tiles then gx, gy = goal.tiles[1][1], goal.tiles[1][2] end
    local function h(k, x, y)
        if k == goal.map then return math.abs(x - gx) + math.abs(y - gy) end
        return 0
    end
    -- (The way you're heading is part of where you are: a turn costs a
    -- little, so of the equally short ways it takes the straightest -
    -- not a staircase of left-down-left-down.)
    -- (a tile is one number - its map's, then its place on it - times 8,
    -- plus the way faced: a text for each was half of what a search cost)
    local turn = M.COST.turn
    local nos, keys, widths, may, count = {}, {}, {}, {}, 0
    local function no(k)
        local n = nos[k]
        if not n then
            count = count + 1
            n = count
            nos[k], keys[n], widths[n], may[n] = n, k, M.data.maps[k].w * 2, allowed(k) and true or false
        end
        return n
    end
    local FACE, SPAN = {Up = 1, Down = 2, Left = 3, Right = 4}, 1 << 20
    local function tile_id(k, x, y) local n = no(k); return (n * SPAN + y * widths[n] + x) * 8 end
    local goalNo = no(goal.map)
    local startTile = tile_id(start.map, start.x, start.y)
    local startId = startTile + (FACE[start.face] or 0)
    -- Facing can save at most one turn on the next step. A more
    -- expensive arrival can never catch up, even on a warp.
    local cheapest = {[startTile] = 0}
    local dist, from, by = {[startId] = 0}, {}, {}
    local open = {}
    heap_push(open, {h(start.map, start.x, start.y), startId, 0})
    local expanded = 0
    while #open > 0 do
        local cur = heap_pop(open)
        local cid = cur[2]
        local dir = cid % 8
        local tid = cid - dir
        local d = dist[cid]
        if cur[3] <= d and d <= cheapest[tid] + turn then   -- (not superseded by a cheaper way here; g kept as is - no float drift)
            expanded = expanded + 1
            if M._stats then M._stats.exp = M._stats.exp + 1 end
            local t = tid // 8
            local n = t // SPAN
            local at, W = t % SPAN, widths[n]
            local x, y = at % W, at // W
            if n == goalNo and goalTiles[x .. "," .. y] then
                local back, path = {}, {}
                while from[cid] do
                    back[#back + 1] = by[cid]
                    cid = from[cid]
                end
                for i = #back, 1, -1 do path[#path + 1] = copy(back[i]) end
                return path, d
            end
            if expanded > (opts.limit or 200000) then return nil, "gave up (searched too far)" end
            local list = movesOf(keys[n], x, y)
            for i = 1, #list do
                local mv = list[i]
                local mn = nos[mv.map] or no(mv.map)
                if may[mn] then
                    local face = FACE[mv.dir]
                    local tile = (mn * SPAN + mv.y * widths[mn] + mv.x) * 8
                    local nid = tile + face
                    local nd = d + mv.cost + ((dir ~= 0 and dir ~= face) and turn or 0)
                    local low = cheapest[tile]
                    if (not low or nd <= low + turn) and (dist[nid] == nil or nd < dist[nid]) then
                        if not low or nd < low then cheapest[tile] = nd end
                        dist[nid], from[nid], by[nid] = nd, cid, mv
                        heap_push(open, {mn == goalNo and nd + math.abs(mv.x - gx) + math.abs(mv.y - gy) or nd, nid, nd})
                    end
                end
            end
        end
    end
    return nil, "no way there"
end

-- The tiles you can stand on to talk to the person at (x, y) on a map,
-- with the way to face: next to them - or across a counter (two away).
function M.talk_spots(key, x, y)
    local out = {}
    for _, d in ipairs(DIR_NAMES) do
        local v = M.DIRS[d]
        -- Standing at (x - v.dx * n, y - v.dy * n), facing d.
        local nx, ny = x - v.dx, y - v.dy
        local c = M.coll(key, nx, ny)
        if c and PERM[c] == LAND then out[#out + 1] = {nx, ny, d}
        elseif c and (c == 0x90 or c == 0x98) then   -- a counter in between
            local fx, fy = x - 2 * v.dx, y - 2 * v.dy
            local f = M.coll(key, fx, fy)
            if f and PERM[f] == LAND then out[#out + 1] = {fx, fy, d} end
        end
    end
    return out
end

-- How many map changes each map is from `from` (by warps and connections,
-- ignoring ledges and people) - for picking the nearest of several places.
function M.map_distances(from) return bfs(map_graph().fwd, from) end

-- A map's key by its name ("CherrygrovePokecenter1F"), or nil.
-- (looked up in a list made once per map data: the plans made ahead ask
-- this for every item and trip)
local keyByName, keysFor = nil, nil
function M.key_of(name)
    local maps = M.data.maps
    if keysFor ~= maps then
        keyByName, keysFor = {}, maps
        for k, m in pairs(maps) do
            if keyByName[m.name] == nil then keyByName[m.name] = k end
        end
    end
    return keyByName[name]
end

-- A short description of a route, for the log: the maps it goes through.
function M.describe(path, from)
    local names, last = {}, from
    for _, mv in ipairs(path) do
        if mv.map ~= last then names[#names + 1] = M.data.maps[mv.map].name; last = mv.map end
    end
    return table.concat(names, " > ")
end

-- Fishing and Headbutt: where to stand (the hunt's fish and tree spots).
--
-- Headbutt trees: CheckHeadbuttTreeTile (home/map_objects.asm) takes
-- COLL_HEADBUTT_TREE $15 and $1D.
M.HEADBUTT_TREE = {[0x15] = true, [0x1D] = true}
-- Fishing: FishFunction's .TryFish only asks that the faced tile's
-- permission is WATER_TILE (PERM 1). Not whirlpools ($24, $2C) or
-- waterfalls ($33) though - plain water only (the build spec, 2026-11-14).
-- The tile you stand on: plain land (not water - fishing while surfing
-- fails), nobody standing there, not a warp or door (no phone calls come
-- on a warp tile, and one step wrong warps you away), not a scene trigger
-- (a cutscene), not a tile that pushes you on.
M.WATER_EDGE = {skip = {[0x24] = true, [0x2C] = true, [0x33] = true}}
function M.fishable(c) return c ~= nil and PERM[c] == WATER and not M.WATER_EDGE.skip[c] end

-- Where M.reachable's flood starts: the player's room, where every save
-- begins. (Not each map's own warps: Ilex Forest's north gate is a warp too,
-- but before Cut the tree at 8,25 keeps the north half out of reach - only
-- a flood from where the player can really get to says so.)
M.HOME = {name = "PlayersHouse2F", x = 3, y = 3}

-- The flag state a flood depends on: who's shown (the objects' hide flags),
-- which scene triggers are walls (M.SCENE_IF - story.lua changes these as
-- it goes, functions too) and which trap doors work (M.WARP_IF). Trainers'
-- beaten flags don't matter (their sight costs extra but isn't a wall).
local function reach_names()
    if reach_cache.names then return reach_cache.names end
    local seen, names = {}, {}
    local function add(n) if type(n) == "string" and n ~= "" and n ~= "-1" and not seen[n] then seen[n] = true; names[#names + 1] = n end end
    for _, m in pairs(M.data.maps) do for _, o in ipairs(m.objs) do add(o[10]) end end
    for _, gates in ipairs({M.WARP_IF, M.WARP_FORCE, M.OPEN_IF, M.WALLS_UNTIL, M.WALLS_IF}) do
        for _, t in pairs(gates) do for _, g in pairs(t) do add(g) end end
    end
    table.sort(names)
    reach_cache.names = names
    return names
end
local function sorted_keys(t)
    local ks = {}
    for k in pairs(t) do ks[#ks + 1] = k end
    table.sort(ks)
    return ks
end
local function reach_state(flag, surf, cut, from)
    local bits = {}
    for i, n in ipairs(reach_names()) do bits[i] = flag(n) and "1" or "0" end
    bits[#bits + 1] = "|"
    for _, name in ipairs(sorted_keys(M.SCENE_IF)) do
        local t = M.SCENE_IF[name]
        for _, tk in ipairs(sorted_keys(t)) do
            bits[#bits + 1] = name .. tk .. (gate_open(t[tk], flag) and "1" or "0")
        end
    end
    bits[#bits + 1] = surf and "|s" or "|-"
    bits[#bits + 1] = cut and "c" or "-"
    for _, f in ipairs(from) do bits[#bits + 1] = "|" .. f.map .. "," .. f.x .. "," .. f.y end
    return table.concat(bits)
end

-- Every tile the player can get to by walking from `from` (a list of
-- {map, x, y}), with world.moves' own rules - so it agrees with M.route:
-- {[mapKey] = {[y * W + x] = true}}.
local function flood(flag, surf, cut, from, covered)
    local opts = {flag = flag, surf = surf, cut = cut}
    local costCache = {}
    local function costsOf(k)
        local c = costCache[k]
        if not c then local b, e = costs_for(k, {flag = flag}); c = {b, e}; costCache[k] = c end
        return c[1], c[2]
    end
    local movesOf = known_moves(opts, costsOf, true)
    local vis = {}
    local qk, qx, qy, head = {}, {}, {}, 1
    local function push(k, x, y)
        local m = M.data.maps[k]
        if not m then return end
        local v = vis[k]
        if not v then v = {}; vis[k] = v end
        local i = y * m.w * 2 + x
        -- The home flood is closed under every move. A second seed
        -- only needs to explore until it joins that known region.
        if v[i] or (covered and covered[k] and covered[k][i]) then return end
        v[i] = true
        qk[#qk + 1], qx[#qx + 1], qy[#qy + 1] = k, x, y
    end
    for _, f in ipairs(from) do
        if M.data.maps[f.map] then push(M.settle(f.map, f.x, f.y)) end
    end
    while head <= #qk do
        local k, x, y = qk[head], qx[head], qy[head]
        head = head + 1
        for _, mv in ipairs(movesOf(k, x, y)) do push(mv.map, mv.x, mv.y) end
    end
    return vis
end

-- peek: only what's kept - nil rather than a new flood (a whole world's
-- worth of looking: for the background, never on the spot).
local function stamped_flood(state, gates, flag, surf, cut, from, base, peek)
    -- Facing and other player metadata do not affect flood seeds.
    local seed = from[1]
    local id = signature({state, gates, surf, cut, seed and seed.map, seed and seed.x, seed and seed.y})
    local entries = reach_cache.stamped or {}
    reach_cache.stamped = entries
    for i = #entries, 1, -1 do
        local entry = entries[i]
        if entry.id == id and entry.base == base then
            return entry
        end
    end
    -- A rematch changes WRAM even when every wall and warp stays put.
    -- Only read individual flags on a stamp miss.
    local topology = reach_state(flag, surf, cut, from) .. gates
    for _, entry in ipairs(entries) do
        if entry.topology == topology and entry.base == base then
            entry.id = id
            return entry
        end
    end
    if peek then return nil end
    local entry = {id = id, topology = topology, base = base,
        vis = flood(flag, surf, cut, from, base and base.vis), sets = {}}
    if #entries >= 8 then table.remove(entries, 1) end
    entries[#entries + 1] = entry
    return entry
end

local function merge_vis(union, vis)
    for k, tiles in pairs(vis) do
        local dest = union[k] or {}
        union[k] = dest
        for i in pairs(tiles) do dest[i] = true end
    end
end

local function cached_flood(flag, surf, cut, from, peek)
    local state = stamp()
    if state then
        local gates = gate_signature(flag)
        local first = stamped_flood(state, gates, flag, surf, cut, {from[1]}, nil, peek)
        if not first then return nil end
        local result = first
        for i = 2, #from do
            local f = from[i]
            if M.data.maps[f.map] then
                local k, x, y = M.settle(f.map, f.x, f.y)
                local tiles = result.vis[k]
                -- Every path from an already reached tile is covered too.
                if not (tiles and tiles[y * M.data.maps[k].w * 2 + x]) then
                    if result == first then
                        result = {vis = {}, sets = {}, ids = {first.id}}
                        merge_vis(result.vis, first.vis)
                    end
                    local extra = stamped_flood(state, gates, flag, surf, cut, {f}, first, peek)
                    if not extra then return nil end
                    result.ids[#result.ids + 1] = extra.id
                    merge_vis(result.vis, extra.vis)
                end
            end
        end
        return result
    end

    -- Without a WRAM hash, keep using the flag-state cache.
    local sig = reach_state(flag, surf, cut, from)
    reach_cache.floods = reach_cache.floods or {}
    local f = reach_cache.floods[sig]
    if not f and peek then return nil end
    if not f then
        f = {vis = flood(flag, surf, cut, from), sets = {}}
        -- (a few flag states kept: an item ball picked up changes it)
        reach_cache.order = reach_cache.order or {}
        table.insert(reach_cache.order, sig)
        reach_cache.floods[sig] = f
        if #reach_cache.order > 4 then reach_cache.floods[table.remove(reach_cache.order, 1)] = nil end
    end
    return f
end

-- The tiles of a map the player can walk to, from the player's room (or
-- opts.from = {map, x, y} or a list of them), with flag(name) the event
-- flags as now: {["x,y"] = true}. opts.surf: across water too. opts.cut:
-- through Cut trees (nil: as M.can_cut says). Cached by the flag state
-- (one flood of the whole world, a second or so, for all maps at once) -
-- don't change the set it gives back. opts.peek: nil when that flood isn't
-- made yet, rather than make it now.
function M.reachable(key, flag, opts)
    opts = opts or {}
    flag = flag or function() return false end
    local from = opts.from
    if from and from.map then from = {from} end
    if not from then
        local hk = M.key_of(M.HOME.name)
        from = hk and {{map = hk, x = M.HOME.x, y = M.HOME.y}} or {}
    end
    local cut = cut_ok(opts)
    local f = cached_flood(flag, opts.surf == true, cut, from, opts.peek)
    if not f then return nil end
    local set = f.sets[key]
    if set then return set end
    set = {}
    local m = M.data.maps[key]
    local v = m and f.vis[key]
    if v then
        local W = m.w * 2
        for i in pairs(v) do set[(i % W) .. "," .. (i // W)] = true end
    end
    -- A union is rebuilt each call, so identify it by its component floods.
    if f.ids then union_ids[set] = signature(f.ids) end
    f.sets[key] = set
    return set
end

-- A Headbutt tree's kind for a trainer ID (GetTreeScore, engine/events/
-- treemons.asm): its coordinate score is ((X*Y + X + Y) // 5) % 10, with X,
-- Y the faced tile's wPlayerMapX/Y (steps + 4); the ID's is the ID % 10.
-- Their difference (coord - ID, mod 10): 0 "rare" (80% a Pokemon, the rare
-- table), 1-4 "good" (50%), 5-9 "weak" (10%).
function M.tree_kind(tx, ty, tid)
    local X, Y = tx + 4, ty + 4
    local coord = ((X * Y + X + Y) // 5) % 10
    local d = (coord - tid % 10) % 10
    if d == 0 then return "rare" elseif d < 5 then return "good" end
    return "weak"
end

-- Can the player stand on (x, y) to fish or Headbutt (see M.WATER_EDGE)?
local function standable(key, x, y, reach, block, warpAt, scene)
    local k = x .. "," .. y
    if not reach[k] or block[k] or warpAt[k] or scene[k] then return false end
    local c = M.coll(key, x, y)
    return c ~= nil and PERM[c] == LAND and not FORCED[c]
end

-- Steps from the anchors to each tile on the map (walking on this map only;
-- cut: through Cut trees too, a tree a step like any other).
local function local_steps(key, flag, anchors, cut)
    local costCache = {}
    local function costsOf(k)
        local c = costCache[k]
        if not c then local b, e = costs_for(k, {flag = flag}); c = {b, e}; costCache[k] = c end
        return c[1], c[2]
    end
    local dist, q, head = {}, {}, 1
    for _, a in ipairs(anchors) do
        local k = a[1] .. "," .. a[2]
        if not dist[k] then dist[k] = 0; q[#q + 1] = a end
    end
    while head <= #q do
        Budget.check()
        local a = q[head]; head = head + 1
        local d = dist[a[1] .. "," .. a[2]]
        for _, mv in ipairs(M.moves(key, a[1], a[2], costsOf, {flag = flag, cut = cut})) do
            local k = mv.x .. "," .. mv.y
            if mv.map == key and (mv.kind == "step" or mv.kind == "jump" or mv.kind == "pushed" or mv.kind == "cut") and not dist[k] then
                dist[k] = d + 1; q[#q + 1] = {mv.x, mv.y}
            end
        end
    end
    return dist
end

-- How many smashable rocks a map has (data: objects with sprite ROCK and
-- SMASHABLE_ROCK - each back on every map load).
function M.rock_count(key)
    local m = M.data.maps[key]
    local n = 0
    for _, o in ipairs(m and m.objs or {}) do if o[3] == "ROCK" and o[4] == "SMASHABLE_ROCK" then n = n + 1 end end
    return n
end

local function find_spots(key, flag, spot, here, surf, cut, reach, unordered)
    local m = M.data.maps[key]
    local block = M.blocked(key, flag)
    local scene = {}
    for _, c in ipairs(m.coords) do scene[c[1] .. "," .. c[2]] = true end
    local fish = spot.method == "fish"
    local smash = spot.method == "rocksmash"
    if not fish and not smash and spot.method ~= "headbutt" then return {} end
    -- (Rock Smash: beside a smashable rock object, facing it)
    local rocks = {}
    if smash then
        for _, o in ipairs(m.objs or {}) do
            if o[3] == "ROCK" and o[4] == "SMASHABLE_ROCK" then rocks[o[1] .. "," .. o[2]] = true end
        end
    end
    if not fish and spot.kind and not spot.tid then return {} end
    local out = {}
    for k in pairs(reach) do
        local x, y = k:match("^(%-?%d+),(%-?%d+)$")
        x, y = tonumber(x), tonumber(y)
        if standable(key, x, y, reach, block, m.warpAt, scene) then
            for _, d in ipairs(DIR_NAMES) do
                local v = M.DIRS[d]
                local tx, ty = x + v.dx, y + v.dy
                local c = M.coll(key, tx, ty)
                if fish then
                    if M.fishable(c) and not block[tx .. "," .. ty] then
                        out[#out + 1] = {x = x, y = y, face = d}
                        break
                    end
                elseif smash then
                    if rocks[tx .. "," .. ty] then out[#out + 1] = {x = x, y = y, face = d, tx = tx, ty = ty} end
                elseif c and M.HEADBUTT_TREE[c] then
                    local kind = spot.tid and M.tree_kind(tx, ty, spot.tid) or nil
                    if not spot.kind or kind == spot.kind then
                        out[#out + 1] = {x = x, y = y, face = d, tx = tx, ty = ty, kind = kind}
                    end
                end
            end
        end
    end
    if unordered or #out == 0 then return out end
    -- Where the distances count from.
    local anchors = {}
    if here and here.map == key then anchors = {{here.x, here.y}}
    elseif here and M.data.maps[here.map] then
        local tiles = {}
        for _, s in ipairs(out) do tiles[#tiles + 1] = {s.x, s.y} end
        local path = M.route(here, {map = key, tiles = tiles}, {flag = flag, surf = surf, cut = cut})
        local last = path and path[#path]
        if last and last.map == key then anchors = {{last.x, last.y}} end
    end
    if #anchors == 0 then
        for _, w in ipairs(m.warps) do
            local k2, wx, wy = M.settle(key, w[1], w[2])
            if k2 == key and reach[wx .. "," .. wy] then anchors[#anchors + 1] = {wx, wy} end
        end
        -- (and the edges you come in across)
        local W, H = m.w * 2, m.h * 2
        for x = 0, W - 1 do
            for _, y in ipairs({0, H - 1}) do if reach[x .. "," .. y] then anchors[#anchors + 1] = {x, y} end end
        end
        for y = 0, H - 1 do
            for _, x in ipairs({0, W - 1}) do if reach[x .. "," .. y] then anchors[#anchors + 1] = {x, y} end end
        end
    end
    local steps = local_steps(key, flag, anchors, cut)
    local avoid = M.avoid(key, flag)
    local face_order = {Up = 1, Down = 2, Left = 3, Right = 4}
    local function rank(s)
        local k = s.x .. "," .. s.y
        local d = steps[k]
        if not d then
            d = 1e6
            for _, a in ipairs(anchors) do d = math.min(d, 1000 + math.abs(s.x - a[1]) + math.abs(s.y - a[2])) end
        end
        if avoid[k] then d = d + 1e7 end
        return d
    end
    for _, s in ipairs(out) do s._r = rank(s) end
    table.sort(out, function(a, b)
        if a._r ~= b._r then return a._r < b._r end
        if a.y ~= b.y then return a.y < b.y end
        if a.x ~= b.x then return a.x < b.x end
        return face_order[a.face] < face_order[b.face]
    end)
    for _, s in ipairs(out) do s._r = nil end
    return out
end

-- Where to stand on a map to fish or Headbutt: {{x, y, face}, ...}, face
-- the way to the water or the tree. spot = {method = "fish"} - one entry
-- per stand tile - or {method = "headbutt", kind = "rare"|"good"|"weak"
-- (nil: any), tid = the trainer ID (needed for a kind)} - one per stand
-- tile and tree, with the tree's tx, ty and kind. Only tiles M.reachable
-- gives. The nearest to `here` ({map, x, y}) first, by steps on the map:
-- from `here` on this map, from where the walk there arrives (another
-- map), or from the map's entrances (no `here`). Tiles in an unbeaten
-- trainer's sight go last. opts: as M.reachable's (surf, cut, from).
function M.stand_spots(key, flag, spot, here, opts, unordered)
    Budget.check()      -- (one clock read: a frame passes if the bot has thought too long)
    local m = M.data.maps[key]
    if not m or not spot then return {} end
    flag = flag or function() return false end
    local cut = cut_ok(opts)
    -- (Surf as Cut: the caller's opts.surf, else whether the party can surf
    -- now - nil meant "no Surf", and a spot only reached over water had no
    -- stand tile: the Cianwood rocks, the Gold catch test, 2026-12-15)
    local surf = surf_ok(opts)
    local reach = M.reachable(key, flag, {from = opts and opts.from, surf = surf, cut = cut})
    local state = here == nil and stamp()
    if not state then return find_spots(key, flag, spot, here, surf, cut, reach, unordered) end
    local id = signature({state, gate_signature(flag), key, spot, surf, cut, union_ids[reach] or tostring(reach)})
    -- Counts can use a ranked list, but never pay for a local distance
    -- flood or expose an unordered list to a walker.
    if unordered and not spotsCache[id] then id = "count:" .. id end
    local spots = memo(spotsCache, id, nil, find_spots, key, flag, spot, here, surf, cut, reach, unordered)
    -- Keep the table address unique for the lifetime of the memo entry.
    spotsCache[id].reach = reach
    return spots
end

-- How many tiles on a map the player can fish from (reachable now).
function M.water_count(key, flag, opts)
    Budget.check()      -- (one clock read: a frame passes if the bot has thought too long)
    return #M.stand_spots(key, flag, {method = "fish"}, nil, opts, true)
end

-- The Headbutt trees the player can reach on a map, by kind for this
-- trainer ID: {rare = n, good = n, weak = n, total = n} (each tree once,
-- however many tiles it's faced from; without tid only total counts).
function M.tree_kinds(key, flag, tid, opts)
    Budget.check()      -- (one clock read: a frame passes if the bot has thought too long)
    local out = {rare = 0, good = 0, weak = 0, total = 0}
    local seen = {}
    for _, s in ipairs(M.stand_spots(key, flag, {method = "headbutt", tid = tid}, nil, opts, true)) do
        local k = s.tx .. "," .. s.ty
        if not seen[k] then
            seen[k] = true
            out.total = out.total + 1
            if s.kind then out[s.kind] = out[s.kind] + 1 end
        end
    end
    return out
end

-- (with the profiler on: a route that took 50 ms or more says why - how many
-- tiles it looked at and how long the walls/people map took; the player
-- stood still that long, 2026-12-19)
do
    local plain = M.route
    M.route = function(...)
        local P = AutocrystalProfiler
        if Budget.quiet or not (P and P.wall and P.note) or M._stats then return plain(...) end
        M._stats = {exp = 0, costT = 0, costN = 0}
        local w0, c0 = P.wall(), os.clock()
        local a, b = plain(...)
        local w1, c1 = P.wall(), os.clock()
        local st = M._stats
        M._stats = nil
        if w0 and w1 and w1 - w0 >= 0.05 then
            local start, goal = ...
            local opts = select(3, ...) or {}
            pcall(P.note, string.format("!! slow route %.0f ms (cpu %.0f) at %s: %s %s,%s -> %s %s,%s = %s, %d tiles looked at, walls/people map %.0f ms for %d map(s), live %s block %s | %s",
                (w1 - w0) * 1000, (c1 - c0) * 1000, os.date("%H:%M:%S"), tostring(start and start.map), tostring(start and start.x), tostring(start and start.y),
                tostring(goal and goal.map), tostring(goal and goal.x), tostring(goal and goal.y), a and (#a .. " moves") or tostring(b),
                st.exp, st.costT * 1000, st.costN, tostring(opts.live ~= nil), tostring(opts.block ~= nil),
                ((debug.traceback("", 2) or ""):gsub("\n%s*", " < "):sub(1, 400))))
        end
        return a, b
    end
end

if Budget.profile then
    flood = Budget.profile("flood", flood)
    M.reach_from = Budget.profile("reach_from", M.reach_from)
    M.stand_spots = Budget.profile("stand_spots", M.stand_spots)
    M.pace_pair = Budget.profile("pace_pair", M.pace_pair)
    M.route = Budget.profile("route", M.route, function(start, goal)
        if start.map ~= goal.map then
            local a, b = M.map(start.map), M.map(goal.map)
            return (a and a.name or tostring(start.map)) .. "->" .. (b and b.name or tostring(goal.map))
        end
    end)
end

return M
