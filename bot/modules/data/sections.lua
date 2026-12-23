-- sections.lua (lives in modules/data/)
-- The run in sections, each ending at a gym:
-- story up to the gym -> hunt every shiny the section has (data/goals.lua:
-- a living dex) -> evolve what has to be -> beat the gym -> next section.
--
-- maps: where wild Pokemon can be met in the section, by the game's map
-- constants (the wild tables' names). Only what's reachable then - e.g.
-- before Falkner Route 32 is behind the badge guard (Route32CooltrainerM
-- at 18,8 - its Ruins of Alph gate at 4,2 is north of him), Dark Cave only
-- its Violet entrance before the rocks (worked out 2026-11-04, pre-Falkner
-- economy notes). Route 46: its north is one-way, but the grass just past
-- the Route 29 gate is open - Phanpy (morning), Spearow. The Ruins'
-- outside grass (Natu, Smeargle) is on the strip by the Union Cave B1F
-- doors - only with Surf (the planner, 2026-11-14). The Inner Chamber's Unown need a chamber puzzle
-- solved first: the Kabuto one is reachable before Falkner, letters A-K, so the shiny one is an I.
-- locked[map]: the event flag that opens a map's wild Pokemon - until it's
-- set, the map isn't in the section's goals (data/goals.lua's M.flag).
-- methods: how wild ones are met: "walk" (grass, caves), "fish" (rod: the
-- best rod the section gives), "headbutt"; "surf" once the bot can.
-- fishMaps / treeMaps: where fishing and Headbutt count - this section's
-- maps and the earlier ones' (a new method opens the old places too).
-- gym: the event flag that says the section is over.
-- gifts: the one-time gifts got in the section's story (data/soft_reset.lua's
-- GIFTS keys, soft-reset until shiny) - their lines count as forms, never
-- hunted (data/goals.lua add_gifts): the copy is owned once the step's done.
-- prizes: the Game Corner's prize Pokemon bought in the section (goals.lua
-- PRIZES keys; plan.prizes is the Game Corner's list, never the hunt's);
-- prizesBlock: they hold up the gym (bought before it) - else just shown.
-- money: the overlay's "MONEY FROM ..." line - the section's money source
-- (key: "joey", "paras" - Big Mushroom / TinyMushroom sales - or a phone
-- caller's last name, "ralph"; label: shown).

-- Kanto's chapters (sections 10-18, below): the same fields, filled in by
-- kanto(n, s) - walk, surf, fish (Good Rod till s.rod says "super"),
-- Headbutt and Rock Smash; fishing on every Johto spot and every Kanto
-- chapter's maps so far (has_water drops the dry ones); Johto's trees and
-- rocks. (2026-12-07)
local JOHTO_FISH = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
    "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE",
    "ROUTE_34", "ROUTE_35", "ILEX_FOREST", "ECRUTEAK_CITY", "ROUTE_42",
    "OLIVINE_CITY", "OLIVINE_PORT", "ROUTE_40", "CIANWOOD_CITY", "UNION_CAVE_B2F", "DARK_CAVE_BLACKTHORN_ENTRANCE",
    "MOUNT_MORTAR_1F_OUTSIDE", "MOUNT_MORTAR_B1F", "ROUTE_43", "LAKE_OF_RAGE",
    "ROUTE_44", "ROUTE_45", "BLACKTHORN_CITY", "WHIRL_ISLAND_SW", "WHIRL_ISLAND_B2F", "WHIRL_ISLAND_LUGIA_CHAMBER",
    "MOUNT_MORTAR_2F_INSIDE", "ROUTE_27", "TOHJO_FALLS", "ROUTE_26"}
local JOHTO_TREES = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST",
    "ROUTE_34", "ROUTE_35", "ROUTE_37", "ECRUTEAK_CITY", "ROUTE_42", "ROUTE_38", "ROUTE_39",
    "ROUTE_43", "LAKE_OF_RAGE", "MAHOGANY_TOWN", "ROUTE_44", "ROUTE_45", "BLACKTHORN_CITY",
    "ROUTE_26", "ROUTE_27"}
local kantoMaps = {}
local function kanto(n, s)
    s.money = s.money or {key = "ralph", label = "RALPH"}
    s.methods = s.methods or {walk = true, surf = true, fish = true, headbutt = true, rocksmash = true}
    s.rod = s.rod or "good"
    for _, mp in ipairs(s.maps) do kantoMaps[#kantoMaps + 1] = mp end
    local fish = {}
    for _, mp in ipairs(JOHTO_FISH) do fish[#fish + 1] = mp end
    for _, mp in ipairs(kantoMaps) do fish[#fish + 1] = mp end
    s.fishMaps = fish
    local trees = {}
    for _, mp in ipairs(JOHTO_TREES) do trees[#trees + 1] = mp end
    for _, mp in ipairs(s.treeMaps or {}) do trees[#trees + 1] = mp end
    s.treeMaps = trees
    s.rockMaps = s.rockMaps or {"DARK_CAVE_VIOLET_ENTRANCE", "ROUTE_40", "CIANWOOD_CITY"}
    -- (Johto's spots only once there's a way back on foot: the S.S. Aqua
    -- lands in Vermilion, Snorlax walls Diglett's Cave and a Black Belt the
    -- Victory Road Gate's way to Route 22 - nothing reaches Johto from
    -- Kanto till Snorlax is fought (the planner knows no ship or train).
    -- The Gold run, 2026-12-13: Aipom's Route 29 tree and Ralph's Route 32
    -- planned from Saffron - "no way there" for half an hour)
    s.locked = s.locked or {}
    for _, list in ipairs({JOHTO_FISH, JOHTO_TREES, s.rockMaps}) do
        for _, mp in ipairs(list) do
            if s.locked[mp] == nil then s.locked[mp] = "EVENT_FOUGHT_SNORLAX" end
        end
    end
    s.kanto = n
    return s
end

return {
    {name = "Before Falkner", gym = "EVENT_BEAT_FALKNER", leader = "Falkner", money = {key = "joey", label = "JOEY"},
        maps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "SPROUT_TOWER_2F", "SPROUT_TOWER_3F", "DARK_CAVE_VIOLET_ENTRANCE", "ROUTE_46",
            "RUINS_OF_ALPH_INNER_CHAMBER"},
        locked = {RUINS_OF_ALPH_INNER_CHAMBER = "EVENT_SOLVED_KABUTO_PUZZLE"},
        -- (by day only once the routes have nothing needed left - data/hunt.lua M.day_last)
        dayLast = {DARK_CAVE_VIOLET_ENTRANCE = true},
        gifts = {"starter"},
        methods = {walk = true}},
    {name = "Before Bugsy", gym = "EVENT_BEAT_BUGSY", leader = "Bugsy", money = {key = "paras", label = "WILD PARAS"},
        maps = {"ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "ROUTE_33", "SLOWPOKE_WELL_B1F", "ILEX_FOREST"},
        locked = {SLOWPOKE_WELL_B1F = "EVENT_AZALEA_TOWN_SLOWPOKETAIL_ROCKET", ILEX_FOREST = "EVENT_CLEARED_SLOWPOKE_WELL"},
        methods = {walk = true, fish = true, headbutt = true}, rod = "old",
        -- (Elm's aide's Togepi egg, a story step: Togepi and Togetic - the
        -- one copy becomes the Togetic by friendship, a Togepi comes by
        -- breeding it later: Gen 2's Togepi can't breed)
        gifts = {"togepi"},
        fishMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE"},
        treeMaps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST"}},
    {name = "Before Whitney", gym = "EVENT_GOT_TM45_ATTRACT", leader = "Whitney", money = {key = "ralph", label = "RALPH"},
        maps = {"ROUTE_34", "ROUTE_35", "NATIONAL_PARK"},
        -- (all behind the Cut tree: not asked for before HM01 is in hand)
        locked = {ROUTE_34 = "EVENT_GOT_HM01_CUT", ROUTE_35 = "EVENT_GOT_HM01_CUT", NATIONAL_PARK = "EVENT_GOT_HM01_CUT"},
        methods = {walk = true, fish = true, headbutt = true}, rod = "old",
        gifts = {"oddEgg"},
        prizes = {"abra", "cubone", "wobbuffet"}, prizesBlock = true,
        -- (still the Old Rod - the Good Rod is Olivine's. Route 34 SHORE,
        -- Route 35 and Ilex's north pond POND: nothing new on the Old Rod.
        -- National Park and Goldenrod: no tile to fish from.)
        fishMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE",
            "ROUTE_34", "ROUTE_35", "ILEX_FOREST"},
        -- (Routes 34/35: the ROUTE tree set; Ilex north: more FOREST trees;
        -- National Park and Goldenrod: none)
        treeMaps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST",
            "ROUTE_34", "ROUTE_35"}},
    -- (Whitney to Morty - docs/section4_draft.md: the Squirtbottle, the
    -- Sudowoodo, Route 37, Ecruteak, the Burned Tower, the Dance Theater.
    -- New: Stantler (night), Koffing; Ledian, Ariados, Pidgeotto, Raticate,
    -- Weezing as wild forms of lines already in; Shuckle by Rock Smash in Dark
    -- Cave. Bill's Eevee and the Sudowoodo: one copy each (story steps). Surf
    -- is got here but needs the Fog Badge - no water. Still the Old Rod.)
    {name = "Before Morty", gym = "EVENT_BEAT_MORTY", leader = "Morty", money = {key = "ralph", label = "RALPH"},
        maps = {"ROUTE_37", "BURNED_TOWER_1F", "BURNED_TOWER_B1F"},
        locked = {ROUTE_37 = "EVENT_FOUGHT_SUDOWOODO", BURNED_TOWER_1F = "EVENT_FOUGHT_SUDOWOODO",
            BURNED_TOWER_B1F = "EVENT_RELEASED_THE_BEASTS"},
        methods = {walk = true, fish = true, headbutt = true, rocksmash = true}, rod = "old",
        gifts = {"eevee", "sudowoodo"},
        -- (rock encounters: treemons.asm RockMonMaps with rocks - Dark Cave
        -- Violet's four)
        rockMaps = {"DARK_CAVE_VIOLET_ENTRANCE"},
        fishMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE",
            "ROUTE_34", "ROUTE_35", "ILEX_FOREST", "ECRUTEAK_CITY", "ROUTE_42"},
        treeMaps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST",
            "ROUTE_34", "ROUTE_35", "ROUTE_37", "ECRUTEAK_CITY", "ROUTE_42"}},
    -- (Morty to Chuck - docs/section5_draft.md: Surf, Routes 38/39, Olivine
    -- (Good Rod, Strength, the Lighthouse), Routes 40/41 by Surf, Cianwood.
    -- New: Magnemite, Meowth (night), Tauros, Miltank (Routes 38/39 morn/day);
    -- Natu, Smeargle on the Ruins' outside strip; Graveler, Ursaring in Dark
    -- Cave's Blackthorn pocket; Mantine and water forms; Good Rod Chinchou,
    -- Shellder, Corsola (day), Staryu (night). Whirl Islands need Whirlpool.
    -- Slowpoke Well B2F (Strength boulder) later.)
    {name = "Before Chuck", gym = "EVENT_BEAT_CHUCK", leader = "Chuck", money = {key = "ralph", label = "RALPH"},
        maps = {"ROUTE_38", "ROUTE_39", "OLIVINE_CITY", "ROUTE_40", "ROUTE_41", "CIANWOOD_CITY",
            "RUINS_OF_ALPH_OUTSIDE", "UNION_CAVE_B2F", "DARK_CAVE_BLACKTHORN_ENTRANCE"},
        methods = {walk = true, surf = true, fish = true, headbutt = true, rocksmash = true}, rod = "good",
        -- (water on earlier maps: their water table only - goals.lua surfMaps)
        surfMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "ROUTE_34", "ROUTE_35", "ILEX_FOREST",
            "ECRUTEAK_CITY", "OLIVINE_PORT"},
        rockMaps = {"DARK_CAVE_VIOLET_ENTRANCE", "ROUTE_40", "CIANWOOD_CITY"},
        fishMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE",
            "ROUTE_34", "ROUTE_35", "ILEX_FOREST", "ECRUTEAK_CITY", "ROUTE_42",
            "OLIVINE_CITY", "OLIVINE_PORT", "ROUTE_40", "CIANWOOD_CITY", "UNION_CAVE_B2F", "DARK_CAVE_BLACKTHORN_ENTRANCE"},
        treeMaps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST",
            "ROUTE_34", "ROUTE_35", "ROUTE_37", "ECRUTEAK_CITY", "ROUTE_42", "ROUTE_38", "ROUTE_39"}},
    -- (Chuck to Jasmine: Fly, the SecretPotion, Jasmine - nothing new to
    -- catch; the Whirl Islands wait for Whirlpool, Pryce's badge.)
    {name = "Before Jasmine", gym = "EVENT_BEAT_JASMINE", leader = "Jasmine", money = {key = "ralph", label = "RALPH"},
        maps = {}, methods = {walk = true}},
    -- (Jasmine to Pryce - docs/section7_draft.md: Route 42, Mt. Mortar's
    -- reachable parts (2F and Kiyo need Waterfall), Mahogany, Route 43, Lake
    -- of Rage, the Rocket Hideout. New: Arbok, Fearow (Route 42 morn/day),
    -- Machop, Marill (Mt. Mortar), Seaking (water), Farfetch'd, Furret (Route
    -- 43 morn/day), Venomoth (night). One-time: the Red Gyarados, an
    -- Electrode. Route 44 and the Whirl Islands wait for the Glacier Badge.)
    {name = "Before Pryce", gym = "EVENT_BEAT_PRYCE", leader = "Pryce", money = {key = "ralph", label = "RALPH"},
        maps = {"ROUTE_42", "MOUNT_MORTAR_1F_OUTSIDE", "MOUNT_MORTAR_1F_INSIDE", "MOUNT_MORTAR_B1F", "ROUTE_43", "LAKE_OF_RAGE"},
        methods = {walk = true, surf = true, fish = true, headbutt = true, rocksmash = true}, rod = "good",
        gifts = {"redGyarados", "electrode1"},
        rockMaps = {"DARK_CAVE_VIOLET_ENTRANCE", "ROUTE_40", "CIANWOOD_CITY"},
        fishMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE",
            "ROUTE_34", "ROUTE_35", "ILEX_FOREST", "ECRUTEAK_CITY", "ROUTE_42",
            "OLIVINE_CITY", "OLIVINE_PORT", "ROUTE_40", "CIANWOOD_CITY", "UNION_CAVE_B2F", "DARK_CAVE_BLACKTHORN_ENTRANCE",
            "MOUNT_MORTAR_1F_OUTSIDE", "MOUNT_MORTAR_B1F", "ROUTE_43", "LAKE_OF_RAGE"},
        treeMaps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST",
            "ROUTE_34", "ROUTE_35", "ROUTE_37", "ECRUTEAK_CITY", "ROUTE_42", "ROUTE_38", "ROUTE_39",
            "ROUTE_43", "LAKE_OF_RAGE", "MAHOGANY_TOWN"}},
    -- (Pryce to Clair and the Dratini - docs/section8_draft.md: the Radio
    -- Tower, Route 44, the Ice Path, Blackthorn, Route 45, the Whirl Islands
    -- (Whirlpool; the B2F falls are surfed down). New: Tangela, Lickitung,
    -- Weepinbell (Route 44); Gligar, Donphan, Skarmory (Route 45), Dratini
    -- (Route 45 Good Rod); Swinub, Delibird, Jynx, Sneasel (Ice Path); Seel,
    -- Horsea, Seadra (Whirl Islands). Waterfall needs this badge: Tyrogue and
    -- Mt. Mortar 2F in section 9. The section's flag is the Dratini - the
    -- badge comes from the Den's test after Clair.)
    {name = "Before Clair", gym = "EVENT_GOT_DRATINI", leader = "Clair", money = {key = "ralph", label = "RALPH"},
        maps = {"ROUTE_44", "ROUTE_45", "ICE_PATH_1F", "ICE_PATH_B1F", "ICE_PATH_B2F_MAHOGANY_SIDE",
            "ICE_PATH_B2F_BLACKTHORN_SIDE", "ICE_PATH_B3F", "WHIRL_ISLAND_NW", "WHIRL_ISLAND_NE", "WHIRL_ISLAND_SW",
            "WHIRL_ISLAND_SE", "WHIRL_ISLAND_CAVE", "WHIRL_ISLAND_B1F", "WHIRL_ISLAND_B2F", "WHIRL_ISLAND_LUGIA_CHAMBER"},
        locked = {ICE_PATH_B2F_MAHOGANY_SIDE = "EVENT_BOULDER_IN_ICE_PATH_1", ICE_PATH_B3F = "EVENT_BOULDER_IN_ICE_PATH_1",
            ICE_PATH_B2F_BLACKTHORN_SIDE = "EVENT_BOULDER_IN_ICE_PATH_1", ROUTE_45 = "EVENT_BOULDER_IN_ICE_PATH_1",
            WHIRL_ISLAND_NW = "EVENT_GOT_HM06_WHIRLPOOL", WHIRL_ISLAND_NE = "EVENT_GOT_HM06_WHIRLPOOL",
            WHIRL_ISLAND_SW = "EVENT_GOT_HM06_WHIRLPOOL", WHIRL_ISLAND_SE = "EVENT_GOT_HM06_WHIRLPOOL",
            WHIRL_ISLAND_CAVE = "EVENT_GOT_HM06_WHIRLPOOL", WHIRL_ISLAND_B1F = "EVENT_GOT_HM06_WHIRLPOOL",
            WHIRL_ISLAND_B2F = "EVENT_GOT_HM06_WHIRLPOOL", WHIRL_ISLAND_LUGIA_CHAMBER = "EVENT_GOT_HM06_WHIRLPOOL"},
        methods = {walk = true, surf = true, fish = true, headbutt = true, rocksmash = true}, rod = "good",
        gifts = {"dratini"},
        surfMaps = {"ROUTE_42", "MOUNT_MORTAR_1F_OUTSIDE", "MOUNT_MORTAR_B1F", "ROUTE_43", "LAKE_OF_RAGE", "BLACKTHORN_CITY"},
        rockMaps = {"DARK_CAVE_VIOLET_ENTRANCE", "ROUTE_40", "CIANWOOD_CITY"},
        fishMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE",
            "ROUTE_34", "ROUTE_35", "ILEX_FOREST", "ECRUTEAK_CITY", "ROUTE_42",
            "OLIVINE_CITY", "OLIVINE_PORT", "ROUTE_40", "CIANWOOD_CITY", "UNION_CAVE_B2F", "DARK_CAVE_BLACKTHORN_ENTRANCE",
            "MOUNT_MORTAR_1F_OUTSIDE", "MOUNT_MORTAR_B1F", "ROUTE_43", "LAKE_OF_RAGE",
            "ROUTE_44", "ROUTE_45", "BLACKTHORN_CITY", "WHIRL_ISLAND_SW", "WHIRL_ISLAND_B2F", "WHIRL_ISLAND_LUGIA_CHAMBER"},
        treeMaps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST",
            "ROUTE_34", "ROUTE_35", "ROUTE_37", "ECRUTEAK_CITY", "ROUTE_42", "ROUTE_38", "ROUTE_39",
            "ROUTE_43", "LAKE_OF_RAGE", "MAHOGANY_TOWN", "ROUTE_44", "ROUTE_45", "BLACKTHORN_CITY"}},
    -- (the Rising Badge to the Champion - docs/section9_draft.md: Waterfall,
    -- Mt. Mortar 2F and Kiyo (Tyrogue), Route 27 by Surf from New Bark, Tohjo
    -- Falls, Route 26, Victory Road, the Elite Four and Lance. New: Doduo,
    -- Ponyta, Sandslash (Route 26 morn/day), Dodrio (Route 27), Rhyhorn,
    -- Rhydon (Victory Road), Machoke (Mt. Mortar 2F). One-time: Kiyo's
    -- Tyrogue. The flag is EVENT_BEAT_ELITE_FOUR - the members' flags are
    -- cleared by every Indigo Center visit. Locks: behind Waterfall - Mt.
    -- Mortar 2F till Kiyo is beaten, the Kanto side till Megan (Tohjo's exit).)
    {name = "Before the Elite Four", gym = "EVENT_BEAT_ELITE_FOUR", leader = "Lance", money = {key = "ralph", label = "RALPH"},
        maps = {"MOUNT_MORTAR_2F_INSIDE", "ROUTE_27", "TOHJO_FALLS", "ROUTE_26", "VICTORY_ROAD"},
        locked = {MOUNT_MORTAR_2F_INSIDE = "EVENT_BEAT_BLACKBELT_KIYO", ROUTE_27 = "EVENT_BEAT_COOLTRAINERF_MEGAN",
            TOHJO_FALLS = "EVENT_BEAT_COOLTRAINERF_MEGAN", ROUTE_26 = "EVENT_BEAT_COOLTRAINERF_MEGAN",
            VICTORY_ROAD = "EVENT_BEAT_COOLTRAINERF_MEGAN"},
        methods = {walk = true, surf = true, fish = true, headbutt = true, rocksmash = true}, rod = "good",
        gifts = {"tyrogue"},
        surfMaps = {"MOUNT_MORTAR_2F_INSIDE", "ROUTE_27", "TOHJO_FALLS", "ROUTE_26"},
        rockMaps = {"DARK_CAVE_VIOLET_ENTRANCE", "ROUTE_40", "CIANWOOD_CITY"},
        fishMaps = {"NEW_BARK_TOWN", "CHERRYGROVE_CITY", "ROUTE_30", "ROUTE_31", "VIOLET_CITY", "DARK_CAVE_VIOLET_ENTRANCE",
            "ROUTE_32", "UNION_CAVE_1F", "UNION_CAVE_B1F", "SLOWPOKE_WELL_B1F", "RUINS_OF_ALPH_OUTSIDE",
            "ROUTE_34", "ROUTE_35", "ILEX_FOREST", "ECRUTEAK_CITY", "ROUTE_42",
            "OLIVINE_CITY", "OLIVINE_PORT", "ROUTE_40", "CIANWOOD_CITY", "UNION_CAVE_B2F", "DARK_CAVE_BLACKTHORN_ENTRANCE",
            "MOUNT_MORTAR_1F_OUTSIDE", "MOUNT_MORTAR_B1F", "ROUTE_43", "LAKE_OF_RAGE",
            "ROUTE_44", "ROUTE_45", "BLACKTHORN_CITY", "WHIRL_ISLAND_SW", "WHIRL_ISLAND_B2F", "WHIRL_ISLAND_LUGIA_CHAMBER",
            "MOUNT_MORTAR_2F_INSIDE", "ROUTE_27", "TOHJO_FALLS", "ROUTE_26"},
        treeMaps = {"ROUTE_29", "ROUTE_30", "ROUTE_31", "ROUTE_36", "ROUTE_46", "ROUTE_32", "ROUTE_33", "AZALEA_TOWN", "ILEX_FOREST",
            "ROUTE_34", "ROUTE_35", "ROUTE_37", "ECRUTEAK_CITY", "ROUTE_42", "ROUTE_38", "ROUTE_39",
            "ROUTE_43", "LAKE_OF_RAGE", "MAHOGANY_TOWN", "ROUTE_44", "ROUTE_45", "BLACKTHORN_CITY",
            "ROUTE_26", "ROUTE_27"}},
    -- ------------------------------------------------------------ Kanto
    -- (2026-12-07, docs/kanto_draft.md: no Fly in the bot - it walks and
    -- surfs, so the chapters go by what's reachable from Vermilion, where
    -- the S.S. Aqua lands: Victory Road Gate's way to Route 22 is blocked by
    -- a Black Belt until Snorlax is fought. Each chapter: its new maps; the
    -- fishing maps grow with every one (Johto's too - the Super Rod, section
    -- 14, opens new tables there). Kanto's Headbutt trees are Route 28's and
    -- Mt. Silver's only (the City set: nothing new); no Rock Smash rocks.)
    kanto(10, {name = "Before Lt. Surge", gym = "EVENT_BEAT_LTSURGE", leader = "Lt. Surge",
        maps = {"VERMILION_CITY", "VERMILION_PORT", "ROUTE_6", "ROUTE_11"}}),
    kanto(11, {name = "Before Sabrina", gym = "EVENT_BEAT_SABRINA", leader = "Sabrina",
        maps = {"ROUTE_5", "ROUTE_7", "ROUTE_8"}}),
    -- (Celadon's Game Corner: Porygon only there - bought with coins, soft-
    -- reset for a shiny; short of money it waits for the errand, never a
    -- stop. Pikachu is wild on Route 2, Larvitar on Mt. Silver.)
    kanto(12, {name = "Before Erika", gym = "EVENT_BEAT_ERIKA", leader = "Erika",
        maps = {"CELADON_CITY", "ROUTE_16"}, prizes = {"porygon"}, prizesBlock = true}),
    -- (Misty: the Power Plant's missing part - Route 9 and 10 by Cerulean)
    kanto(13, {name = "Before Misty", gym = "EVENT_BEAT_MISTY", leader = "Misty",
        maps = {"CERULEAN_CITY", "ROUTE_4", "ROUTE_9", "ROUTE_10_NORTH", "ROUTE_24", "ROUTE_25"}}),
    -- (Janine: the Expansion Card (Lavender), Rock Tunnel, Routes 12-15 and
    -- 18, the Super Rod (Route 12), Snorlax (Vermilion - the Poke Flute
    -- station), Diglett's Cave behind it)
    kanto(14, {name = "Before Janine", gym = "EVENT_BEAT_JANINE", leader = "Janine",
        maps = {"ROUTE_10_SOUTH", "ROCK_TUNNEL_1F", "ROCK_TUNNEL_B1F", "ROUTE_12", "ROUTE_13", "ROUTE_14", "ROUTE_15",
            "FUCHSIA_CITY", "ROUTE_18", "DIGLETTS_CAVE"},
        locked = {DIGLETTS_CAVE = "EVENT_FOUGHT_SNORLAX"}, rod = "super", gifts = {"snorlax"}}),
    -- (Brock: through Diglett's Cave to Route 2 - Pewter (the Silver Wing),
    -- Mt. Moon, Viridian, Pallet, Route 22)
    kanto(15, {name = "Before Brock", gym = "EVENT_BEAT_BROCK", leader = "Brock",
        maps = {"ROUTE_2", "ROUTE_3", "MOUNT_MOON", "ROUTE_1", "VIRIDIAN_CITY", "PALLET_TOWN", "ROUTE_22"}, rod = "super"}),
    -- (Blaine: the sea south of Fuchsia and Pallet, Cinnabar - Blue is there)
    kanto(16, {name = "Before Blaine", gym = "EVENT_BEAT_BLAINE", leader = "Blaine",
        maps = {"ROUTE_19", "ROUTE_20", "ROUTE_21", "CINNABAR_ISLAND"}, rod = "super"}),
    -- (Blue in Viridian; Lugia in the Whirl Islands with the Silver Wing)
    kanto(17, {name = "Before Blue", gym = "EVENT_BEAT_BLUE", leader = "Blue", maps = {}, rod = "super", gifts = {"lugia"}}),
    -- (Red: Oak opens Mt. Silver at 16 badges - Route 28, the Silver Cave)
    -- (gym RED_BEATEN: goals.lua M.special - no flag survives his credits)
    kanto(18, {name = "Before Red", gym = "RED_BEATEN", leader = "Red",
        maps = {"ROUTE_28", "SILVER_CAVE_OUTSIDE", "SILVER_CAVE_ROOM_1", "SILVER_CAVE_ROOM_2", "SILVER_CAVE_ROOM_3",
            "SILVER_CAVE_ITEM_ROOMS"},
        locked = {ROUTE_28 = "EVENT_OPENED_MT_SILVER", SILVER_CAVE_OUTSIDE = "EVENT_OPENED_MT_SILVER",
            SILVER_CAVE_ROOM_1 = "EVENT_OPENED_MT_SILVER", SILVER_CAVE_ROOM_2 = "EVENT_OPENED_MT_SILVER",
            SILVER_CAVE_ROOM_3 = "EVENT_OPENED_MT_SILVER", SILVER_CAVE_ITEM_ROOMS = "EVENT_OPENED_MT_SILVER"},
        rod = "super", treeMaps = {"ROUTE_28", "SILVER_CAVE_OUTSIDE"}}),
}
