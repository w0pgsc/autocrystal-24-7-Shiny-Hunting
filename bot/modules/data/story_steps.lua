-- story_steps.lua (lives in modules/data/)
-- The story, from the player's room to Elder Li at the top of Sprout Tower
-- and Falkner's gym trainers (section 1: then the hunt, then Falkner), then
-- section 2 - Elm's aide's egg to Bugsy's gym trainers (then the hunt,
-- then Bugsy), then section 3 - Ilex Forest's Farfetch'd and Cut to
-- Whitney's gym trainers (then the hunt, then Whitney and her badge).
-- Played by data/story.lua: a step is skipped when it's done -
--   done = "EVENT_..."      that event flag is set (constants/event_flags.asm)
--   done = {balls = true}   there's a Poke Ball in the bag
--   done = {level = n}      the team's fighters (or the lead, without a team) are at level n+;
--                           n = "next": the next big fight's top level +2 (data/big_fights.lua)
--   done = {sleeper = true} something owned knows a sleep move (the catcher)
--   done = {owns = {names}} one of those species is owned (party or box)
--   done = {roles = true}   the catchers are trained (M.role_next has nobody left)
--   done = {scene = {addr, value}, flag = "EVENT_..."}
--                           that flag set and the map's scene byte at addr not that value
--   done = {flypoint = n}   the town's fly point (SPAWN_* n) is set - walked into it
--   done = {knows = "MOVE"} a party Pokemon knows that move (the HM slave's Cut)
--   done = {bit = {addr, mask}}
--                           that bit of a RAM byte is set (wPokegearFlags' Radio Card)
--   passed = "EVENT_..."    done for good once that flag is set too
--   optional = true         not done after its actions: go on, try again next run
--   testOnly = true         skipped with SHINY_ONLY (the stream: no regular catches)
--   no done                 a walk: done once any later step is
--   section = n             the section it's in (data/sections.lua; none: 1) - play.lua
--                           runs a section's steps while that section is the current one
--   leader = true           the gym leader: run after the section's hunt and evolving
--                           (a lost fight: 2 more levels, again - data/story.lua)
-- actions, in order:
--   {go = {map, x, y}}               walk there (scene triggers on the way run)
--   {talk = {map, script}}           walk up to that person/thing and press A
--   {talk = {map, script, times = {"NITE"}}}
--                                    ...only at those times of day (the officers: night only)
--   {gift = "name"}                  a one-time gift, soft-reset for a shiny (data/soft_reset.lua)
--   {farfetchd = map}                herd Ilex Forest's Farfetch'd back to its master
--   {teachHm = "MOVE"}               teach that HM to the HM slave (data/tms.lua)
--   {train = {map, level, near}}     fight wild ones there (grass, or a cave/tower floor),
--                                    each team fighter in turn up front
--   {catch = {map, species, times}}  catch one of those (not shiny) there, at those times of day
--   {roles = {map, near}}           train the catchers there (switch-training: the
--                                    future catcher, then the second catcher)
--   {puzzle = {map, x, y}}           a Ruins of Alph stone puzzle: stand at x, y facing up, A,
--                                    solve it (data/unown_puzzle.lua)
--   {heal = true}                    heal at the nearest Pokemon Center (the team's PC moves too)
--   {room = n}                       n party slots empty (a Center's PC), if they aren't
--   {scene = {map, x, y}}            walk onto a scene trigger kept a wall for the planner
--                                    (the Azalea rival's) - open for this walk
-- Maps by their pokecrystal names; tiles in steps (2 per block).

-- (the Elite Four rooms - walled in once entered: actions that need the
-- way back out skip these, story.lua skipIn)
local E4_ROOMS = {"WillsRoom", "KogasRoom", "BrunosRoom", "KarensRoom", "LancesRoom"}
-- (the S.S. Aqua's maps: a restart on board goes on from there)
local SHIP = {"FastShip1F", "FastShipB1F", "FastShipCabins_NNW_NNE_NE", "FastShipCabins_SW_SSW_NW",
    "FastShipCabins_SE_SSE_CaptainsCabin"}

return {
    {name = "Downstairs - Mom gives the Pokegear", done = "EVENT_PLAYERS_HOUSE_MOM_1",
        -- (the right of her two trigger tiles, straight down from the stairs)
        actions = {{go = {"PlayersHouse1F", 9, 4}}}},

    {name = "Prof. Elm's lab - take Totodile", done = "EVENT_GOT_TOTODILE_FROM_ELM",
        actions = {{go = {"ElmsLab", 7, 4}}, {gift = "totodile"}}},

    {name = "Route 29, Cherrygrove, Route 30 - Mr. Pokemon's egg", done = "EVENT_GOT_MYSTERY_EGG_FROM_MR_POKEMON",
        -- (walking in starts his scene: the egg, then Prof. Oak and the Pokedex)
        actions = {{go = {"MrPokemonsHouse", 3, 6}}}},

    {name = "Back through Cherrygrove - the rival", done = "EVENT_RIVAL_CHERRYGROVE_CITY",
        -- (his trigger: the road east out of town; a battle you may lose)
        actions = {{go = {"CherrygroveCity", 33, 7}}}},

    {name = "Back to Elm - the police, then the egg", done = "EVENT_GAVE_MYSTERY_EGG_TO_ELM",
        -- (the officer's trigger, then Elm)
        actions = {{go = {"ElmsLab", 4, 5}}, {talk = {"ElmsLab", "ProfElmScript"}}}},

    {name = "Elm's aide - Poke Balls", done = {aideBalls = true},
        actions = {{go = {"ElmsLab", 4, 8}}}},

    -- The two catchers, caught early - the starter still weak enough to take
    -- them low with one hit, crits risked (a regular one may faint: the next
    -- one will do) - so few balls go on them. The catcher: a Caterpie (Route 30, morning
    -- or day; trained to a Lv 15 Butterfree later). The second catcher: a
    -- Zubat (Dark Cave, off Route 31, any time; trained to Lv 8-9). At night
    -- there's no Caterpie: the step waits - the hunt goes for one later.
    {name = "Route 30 - a Caterpie for the catcher (morning or day)", done = {owns = {"CATERPIE", "METAPOD", "BUTTERFREE"}}, optional = true,
        actions = {{catch = {map = "Route30", species = {"Caterpie"}, times = {"MORN", "DAY"}}}}},
    {name = "Dark Cave - a Zubat, the second catcher", done = {owns = {"ZUBAT", "GOLBAT", "CROBAT"}}, optional = true,
        actions = {{catch = {map = "DarkCaveVioletEntrance", species = {"Zubat"}}}}},

    {name = "Routes 29, 30, 31 - to Violet City (in front of the Pokemon Center)", done = {flypoint = 16},
        actions = {{go = {"VioletCity", 31, 26}}}},

    {name = "Train the catchers on Route 31 (the future catcher to its sleep move, the second catcher to its level)",
        done = {roles = true}, optional = true,
        actions = {{roles = {map = "Route31", near = {6, 7}}}}},

    -- The trapper, the third job a regular one may do: a Gastly - Route 31 at night (5% of
    -- encounters; Sprout Tower 2F has more, but its Sages' Bellsprout would
    -- come first). After the catchers are trained, caught the shiny way
    -- (shinyWay): Butterfree's Sleep Powder, the Zubat's Leech Life - the
    -- starter's Normal moves can't touch a Ghost, and a full-HP one ate the
    -- aide's last Poke Balls once (review, 2026-11-14). By day the step
    -- waits - the hunt goes for one at night, then trains it to Mean Look.
    -- A real shiny Gastly takes the job over later.
    {name = "Route 31 at night - a Gastly, the trapper", done = {owns = {"GASTLY", "HAUNTER", "GENGAR"}}, optional = true,
        actions = {{catch = {map = "Route31", species = {"Gastly"}, times = {"NITE"}, shinyWay = true}}}},

    -- (passed: once Li is beaten "next" is Falkner, then Bugsy - this step
    -- would train for them on Route 31 at every start)
    {name = "Train the team on Route 31 for the next big fight (Elder Li: top Lv 10, so Lv 12)", done = {level = "next"},
        passed = "EVENT_GOT_HM05_FLASH",
        actions = {{train = {map = "Route31", level = "next", near = {6, 7}}}}},


    {name = "Sprout Tower - Elder Li (Flash)", done = "EVENT_GOT_HM05_FLASH",
        actions = {{talk = {"SproutTower3F", "SageLiScript"}}}},

    {name = "Violet Gym - Bird Keeper Abe (not Falkner)", done = "EVENT_BEAT_BIRD_KEEPER_ABE",
        actions = {{talk = {"VioletGym", "TrainerBirdKeeperAbe"}}}},
    {name = "Violet Gym - Bird Keeper Rod (not Falkner)", done = "EVENT_BEAT_BIRD_KEEPER_ROD",
        actions = {{talk = {"VioletGym", "TrainerBirdKeeperRod"}}}},

    {name = "Ruins of Alph - the Kabuto puzzle (Unown appear)", done = "EVENT_SOLVED_KABUTO_PUZZLE", optional = true,
        actions = {{puzzle = {"RuinsOfAlphKabutoChamber", 3, 3}}}},

    -- The gym leader: after the section's hunt and evolving (leader = true -
    -- play.lua runs these then). Trained to his top level +2 (Falkner's
    -- Pidgeotto, Lv 9: Lv 11), healed, then him. A loss whites out: 2 more
    -- levels and again (data/story.lua). His win sets Abe's and Rod's flags
    -- too - they're beaten before, above - and Elm calls on the next walk
    -- outside: his aide comes to the Violet Center with an egg.
    {name = "Violet Gym - Falkner (the Zephyr Badge)", done = "EVENT_BEAT_FALKNER", leader = true,
        actions = {{train = {map = "Route31", level = "next", near = {6, 7}}}, {heal = true},
            {talk = {"VioletGym", "VioletGymFalknerScript"}}}},

    -- ------------------------------------------------ section 2: to Bugsy

    -- Elm's aide in the Violet Center: the egg (Togepi) - only with room in
    -- the party (6: "party full"); it opens Route 32 (its Cooltrainer turns
    -- you back till then). Elm's call comes on a step outside first.
    {section = 2, name = "Violet Pokemon Center - Elm's aide's egg", done = "EVENT_GOT_TOGEPI_EGG_FROM_ELMS_AIDE",
        actions = {{go = {"VioletCity", 31, 26}}, {room = 1}, {gift = "togepi"}}},

    -- Route 32, north to south (the Slowpoke Tail seller at 7,71 asks once:
    -- NO, free either way). Optional: one not beaten now is tried next run.
    {section = 2, name = "Route 32 - Youngster Albert", done = "EVENT_BEAT_YOUNGSTER_ALBERT", optional = true,
        actions = {{talk = {"Route32", "TrainerYoungsterAlbert"}}}},
    {section = 2, name = "Route 32 - Picnicker Liz", done = "EVENT_BEAT_PICNICKER_LIZ", optional = true,
        actions = {{talk = {"Route32", "TrainerPicnickerLiz1"}}}},
    {section = 2, name = "Route 32 - Camper Roland", done = "EVENT_BEAT_CAMPER_ROLAND", optional = true,
        actions = {{talk = {"Route32", "TrainerCamperRoland"}}}},
    {section = 2, name = "Route 32 - Fisher Henry", done = "EVENT_BEAT_FISHER_HENRY", optional = true,
        actions = {{talk = {"Route32", "TrainerFisherHenry"}}}},
    {section = 2, name = "Route 32 - Fisher Justin", done = "EVENT_BEAT_FISHER_JUSTIN", optional = true,
        actions = {{talk = {"Route32", "TrainerFisherJustin"}}}},
    {section = 2, name = "Route 32 - Fisher Ralph", done = "EVENT_BEAT_FISHER_RALPH", optional = true,
        actions = {{talk = {"Route32", "TrainerFisherRalph1"}}}},
    {section = 2, name = "Route 32 - Youngster Gordon", done = "EVENT_BEAT_YOUNGSTER_GORDON", optional = true,
        actions = {{talk = {"Route32", "TrainerYoungsterGordon"}}}},
    {section = 2, name = "Route 32 - Bird Keeper Peter", done = "EVENT_BEAT_BIRD_KEEPER_PETER", optional = true,
        actions = {{talk = {"Route32", "TrainerBirdKeeperPeter"}}}},

    -- The Old Rod: the Fishing Guru in Route 32's Pokemon Center, YES to
    -- "Would you like one of my RODS?".
    {section = 2, name = "Route 32 Pokemon Center - the Fishing Guru's Old Rod", done = "EVENT_GOT_OLD_ROD",
        actions = {{talk = {"Route32Pokecenter1F", "Route32Pokecenter1FFishingGuruScript"}}}},

    -- Union Cave 1F, from Route 32 to Route 33: Hiker Russell stands in the
    -- narrow way (not optional); the rest for money and EXP.
    {section = 2, name = "Union Cave - Hiker Russell", done = "EVENT_BEAT_HIKER_RUSSELL",
        actions = {{talk = {"UnionCave1F", "TrainerHikerRussell"}}}},
    {section = 2, name = "Union Cave - Hiker Daniel", done = "EVENT_BEAT_HIKER_DANIEL", optional = true,
        actions = {{talk = {"UnionCave1F", "TrainerHikerDaniel"}}}},
    {section = 2, name = "Union Cave - Firebreather Bill", done = "EVENT_BEAT_FIREBREATHER_BILL", optional = true,
        actions = {{talk = {"UnionCave1F", "TrainerFirebreatherBill"}}}},
    {section = 2, name = "Union Cave - Pokemaniac Larry", done = "EVENT_BEAT_POKEMANIAC_LARRY", optional = true,
        actions = {{talk = {"UnionCave1F", "TrainerPokemaniacLarry"}}}},
    {section = 2, name = "Union Cave - Firebreather Ray", done = "EVENT_BEAT_FIREBREATHER_RAY", optional = true,
        actions = {{talk = {"UnionCave1F", "TrainerFirebreatherRay"}}}},

    -- Route 33: Hiker Anthony spins by the way to Azalea (not optional).
    {section = 2, name = "Route 33 - Hiker Anthony", done = "EVENT_BEAT_HIKER_ANTHONY",
        actions = {{talk = {"Route33", "TrainerHikerAnthony"}}}},

    -- Kurt: talking to him sends him to the well - the Rocket in front of
    -- its door goes.
    {section = 2, name = "Azalea Town - Kurt (to Slowpoke Well)", done = "EVENT_AZALEA_TOWN_SLOWPOKETAIL_ROCKET",
        actions = {{talk = {"KurtsHouse", "Kurt1"}}}},

    -- Trained for the next big fight - Bugsy, top Lv 16; the rival's top is
    -- 16 too - before the well (its boss has a Lv 14 Koffing). Done for good
    -- once the well is cleared: the rival's step trains again if it has to.
    {section = 2, name = "Train the team on Route 33 for the next big fight (the rival, Bugsy: top Lv 16, so Lv 18)", done = {level = "next"},
        passed = "EVENT_CLEARED_SLOWPOKE_WELL",
        actions = {{train = {map = "Route33", level = "next"}}}},

    -- Slowpoke Well B1F: the four Rockets in the way, the one at 5,2 last -
    -- his win heals the party, warps you to Kurt's house and moves the
    -- Rocket off the Azalea Gym's door.
    {section = 2, name = "Slowpoke Well - Rocket Grunt (first)", done = "EVENT_BEAT_ROCKET_GRUNTM_29",
        actions = {{talk = {"SlowpokeWellB1F", "TrainerGruntM29"}}}},
    {section = 2, name = "Slowpoke Well - Rocket Grunt (second)", done = "EVENT_BEAT_ROCKET_GRUNTF_1",
        actions = {{talk = {"SlowpokeWellB1F", "TrainerGruntF1"}}}},
    {section = 2, name = "Slowpoke Well - Rocket Grunt (third)", done = "EVENT_BEAT_ROCKET_GRUNTM_2",
        actions = {{talk = {"SlowpokeWellB1F", "TrainerGruntM2"}}}},
    {section = 2, name = "Slowpoke Well - the Rockets' boss", done = "EVENT_CLEARED_SLOWPOKE_WELL",
        actions = {{talk = {"SlowpokeWellB1F", "TrainerGruntM1"}}}},

    -- The rival, by Azalea's west gate to Ilex Forest: his battle starts on
    -- 5,10 / 5,11 once the well is cleared (walls for the planner till
    -- this step - data/story.lua). Not one you may lose: a whiteout, then
    -- 2 more levels and again. Done when his scene (wAzaleaTownSceneID) is
    -- off again.
    {section = 2, name = "Azalea Town - the rival (by the Ilex Forest gate)",
        done = {scene = {0xD990, 1}, flag = "EVENT_CLEARED_SLOWPOKE_WELL"},
        actions = {{train = {map = "Route33", level = "next"}}, {heal = true}, {scene = {"AzaleaTown", 5, 10}}}},

    -- Bugsy's gym trainers - not Bugsy (his win would set their flags, and
    -- he ends the section): the Twins by the door first (they see you come
    -- in), then Al, Benny (he spins - talked to), Josh.
    {section = 2, name = "Azalea Gym - Twins Amy & May (not Bugsy)", done = "EVENT_BEAT_TWINS_AMY_AND_MAY",
        actions = {{talk = {"AzaleaGym", "TrainerTwinsAmyandmay1"}}}},
    {section = 2, name = "Azalea Gym - Bug Catcher Al (not Bugsy)", done = "EVENT_BEAT_BUG_CATCHER_AL",
        actions = {{talk = {"AzaleaGym", "TrainerBugCatcherAl"}}}},
    {section = 2, name = "Azalea Gym - Bug Catcher Benny (not Bugsy)", done = "EVENT_BEAT_BUG_CATCHER_BENNY",
        actions = {{talk = {"AzaleaGym", "TrainerBugCatcherBenny"}}}},
    {section = 2, name = "Azalea Gym - Bug Catcher Josh (not Bugsy)", done = "EVENT_BEAT_BUG_CATCHER_JOSH",
        actions = {{talk = {"AzaleaGym", "TrainerBugCatcherJosh"}}}},

    -- Bugsy: after section 2's hunt and evolving (Scyther, Lv 16: Lv 18).
    {section = 2, name = "Azalea Gym - Bugsy (the Hive Badge)", done = "EVENT_BEAT_BUGSY", leader = true,
        actions = {{train = {map = "Route33", level = "next"}}, {heal = true},
            {talk = {"AzaleaGym", "AzaleaGymBugsyScript"}}}},

    -- ------------------------------------------------ section 3: to Whitney

    -- The Farfetch'd: it only turns on its spot; each talk moves it to the
    -- next fixed spot by the side you talk from. Its spot is kept in
    -- wFarfetchdPosition (0xD964, part of the save). The 10th spot (6,28)
    -- brings the charcoal master out at 5,28. All south of the Cut tree.
    {section = 3, name = "Ilex Forest - herd the Farfetch'd", done = "EVENT_HERDED_FARFETCHD",
        actions = {{farfetchd = "IlexForest"}}},

    -- (no question; the HM pocket always has room. The bird ends at 6,28,
    -- so he's talked to from 5,29 or 4,28)
    {section = 3, name = "Ilex Forest - the charcoal master's HM01 Cut", done = "EVENT_GOT_HM01_CUT",
        actions = {{talk = {"IlexForest", "IlexForestCharcoalMasterScript"}}}},

    -- Cut to the HM slave (a real shiny Sentret/Furret), over its weakest
    -- non-HM move - never the starter: an HM stays till Blackthorn's Move
    -- Deleter.
    {section = 3, name = "Teach Cut to the HM slave", done = {knows = "CUT"},
        actions = {{teachHm = "CUT"}}},

    -- Ilex Forest's northwest corner and the way to Route 34 are behind the
    -- Cut tree; the Headbutt man's corner (columns 14-29) is not.
    -- (he's at 15,14 facing right: most likely talked to from 15,15, a ledge
    -- tile you can stand on - check in game)
    {section = 3, name = "Ilex Forest - the Headbutt man's TM02", done = "EVENT_GOT_TM02_HEADBUTT", optional = true,
        actions = {{talk = {"IlexForest", "IlexForestHeadbuttGuyScript"}}}},
    -- (sight 0: he never sees you - talked to from 13,1, his only open side)
    {section = 3, name = "Ilex Forest - Bug Catcher Wayne", game = "crystal", done = "EVENT_BEAT_BUG_CATCHER_WAYNE", optional = true,
        actions = {{talk = {"IlexForest", "TrainerBugCatcherWayne"}}}},

    {section = 3, name = "Route 34 gate - TM12 Sweet Scent", done = "EVENT_GOT_TM12_SWEET_SCENT", optional = true,
        actions = {{talk = {"Route34IlexForestGate", "Route34IlexForestGateTeacherScript"}}}},

    -- Route 34, south to north: money and EXP - none of them stands in the
    -- way (each can be walked round). Irene, Jenn and Kate (and the Nugget
    -- at 7,30) are on the south pond: Surf, later.
    {section = 3, name = "Route 34 - Youngster Samuel", done = "EVENT_BEAT_YOUNGSTER_SAMUEL", optional = true,
        actions = {{talk = {"Route34", "TrainerYoungsterSamuel"}}}},
    {section = 3, name = "Route 34 - Pokefan Brandon", done = "EVENT_BEAT_POKEFANM_BRANDON", optional = true,
        actions = {{talk = {"Route34", "TrainerPokefanmBrandon"}}}},
    {section = 3, name = "Route 34 - Picnicker Gina", done = "EVENT_BEAT_PICNICKER_GINA", optional = true,
        actions = {{talk = {"Route34", "TrainerPicnickerGina1"}}}},
    {section = 3, name = "Route 34 - Youngster Ian", done = "EVENT_BEAT_YOUNGSTER_IAN", optional = true,
        actions = {{talk = {"Route34", "TrainerYoungsterIan"}}}},
    {section = 3, name = "Route 34 - Camper Todd", done = "EVENT_BEAT_CAMPER_TODD", optional = true,
        actions = {{talk = {"Route34", "TrainerCamperTodd1"}}}},
    -- (a talk-only script: he fights only at night (checktime NITE); by day
    -- he just talks and sets nothing - tried again next run)
    {section = 3, name = "Route 34 - Officer Keith (night)", done = "EVENT_BEAT_OFFICER_KEITH", optional = true,
        actions = {{talk = {"Route34", "OfficerKeithScript", times = {"NITE"}}}}},

    -- The Day-Care man's Odd Egg: on the first talk inside, with room in the
    -- party, no question. The egg is rolled at that moment (special
    -- GiveOddEgg): soft-reset until any shiny baby.
    {section = 3, name = "Route 34 Day-Care - the Odd Egg", game = "crystal", done = "EVENT_GOT_ODD_EGG",
        actions = {{go = {"DayCare", 2, 4}}, {room = 1}, {gift = "oddEgg"}}},

    -- (done once Goldenrod's fly point is set - SPAWN_GOLDENROD 20, walking
    -- in does it; it also sets ENGINE_REACHED_GOLDENROD: phone rematches)
    {section = 3, name = "Route 34 - to Goldenrod City (in front of the Pokemon Center)", done = {flypoint = 20},
        actions = {{go = {"GoldenrodCity", 15, 28}}}},

    -- The Bicycle: YES to "...ride a BICYCLE and adver-/tise for me?".
    {section = 3, name = "Goldenrod Bike Shop - the Bicycle", done = "EVENT_GOT_BICYCLE",
        actions = {{talk = {"GoldenrodBikeShop", "GoldenrodBikeShopClerkScript"}}}},

    -- The Radio Card quiz: YES, YES, YES, NO, YES, NO. A wrong answer ends
    -- it: talk again. For Pokemon March (Sun, Tue, Thu and Sat): twice the
    -- walking encounters.
    -- Done by wPokegearFlags (0xD957) bit 1: the card has no event flag.
    {section = 3, name = "Radio Tower 1F - the Radio Card quiz", done = {bit = {0xD957, 0x02}},
        actions = {{talk = {"RadioTower1F", "RadioTower1FRadioCardWomanScript"}}}},

    -- The Coin Case: an item ball at 7,25, for the Game Corner's prize
    -- Pokemon. Skip the haircut brothers.
    {section = 3, name = "Goldenrod Underground - the Coin Case", done = "EVENT_GOLDENROD_UNDERGROUND_COIN_CASE",
        actions = {{talk = {"GoldenrodUnderground", "GoldenrodUndergroundCoinCase"}}}},
    {section = 3, name = "Goldenrod Underground - Super Nerd Eric", done = "EVENT_BEAT_SUPER_NERD_ERIC", optional = true,
        actions = {{talk = {"GoldenrodUnderground", "TrainerSupernerdEric"}}}},
    {section = 3, name = "Goldenrod Underground - Super Nerd Teru", done = "EVENT_BEAT_SUPER_NERD_TERU", optional = true,
        actions = {{talk = {"GoldenrodUnderground", "TrainerSupernerdTeru"}}}},
    -- (he spins fast)
    {section = 3, name = "Goldenrod Underground - Pokemaniac Issac", done = "EVENT_BEAT_POKEMANIAC_ISSAC", optional = true,
        actions = {{talk = {"GoldenrodUnderground", "TrainerPokemaniacIssac"}}}},
    {section = 3, name = "Goldenrod Underground - Pokemaniac Donald", done = "EVENT_BEAT_POKEMANIAC_DONALD", optional = true,
        actions = {{talk = {"GoldenrodUnderground", "TrainerPokemaniacDonald"}}}},

    -- Route 35, south (the Goldenrod gate) to north (the National Park
    -- gate at 3,5), from the collision grid (2026-11-15): Camper Ivan (4,19)
    -- spins over row 19, which the way north has to cross at 2, 3 or 5;
    -- Juggler Irwin (5,10) and Firebreather Walt (2,10) spin on both sides
    -- of the only gap, 3-4,10 - all three in the way (not optional). Kim
    -- (sight 1, the 4-wide way), Brooke and Elliot (facing down: passed
    -- behind them on row 19) and Bryan (sight 0, the east strip) can be
    -- walked round: money and EXP.
    {section = 3, name = "Route 35 - Picnicker Kim", done = "EVENT_BEAT_PICNICKER_KIM", optional = true,
        actions = {{talk = {"Route35", "TrainerPicnickerKim"}}}},
    -- (sight 0, facing down: talked to from 14,29)
    {section = 3, name = "Route 35 - Bird Keeper Bryan", done = "EVENT_BEAT_BIRD_KEEPER_BRYAN", optional = true,
        actions = {{talk = {"Route35", "TrainerBirdKeeperBryan"}}}},
    {section = 3, name = "Route 35 - Camper Elliot", done = "EVENT_BEAT_CAMPER_ELLIOT", optional = true,
        actions = {{talk = {"Route35", "TrainerCamperElliot"}}}},
    {section = 3, name = "Route 35 - Picnicker Brooke", done = "EVENT_BEAT_PICNICKER_BROOKE", optional = true,
        actions = {{talk = {"Route35", "TrainerPicnickerBrooke"}}}},
    {section = 3, name = "Route 35 - Camper Ivan", done = "EVENT_BEAT_CAMPER_IVAN",
        actions = {{talk = {"Route35", "TrainerCamperIvan"}}}},
    {section = 3, name = "Route 35 - Juggler Irwin", done = "EVENT_BEAT_JUGGLER_IRWIN",
        actions = {{talk = {"Route35", "TrainerJugglerIrwin"}}}},
    {section = 3, name = "Route 35 - Firebreather Walt", done = "EVENT_BEAT_FIREBREATHER_WALT",
        actions = {{talk = {"Route35", "TrainerFirebreatherWalt"}}}},
    -- Arnie: his number (data/callers.lua asks for it) brings the Yanma
    -- swarm - only his own calls start it (Route 35, 30% Yanma). By the Cut
    -- tree at 17,6, off the way north.
    {section = 3, name = "Route 35 - Bug Catcher Arnie (his number: the Yanma swarm)", done = "EVENT_BEAT_BUG_CATCHER_ARNIE", optional = true,
        actions = {{talk = {"Route35", "TrainerBugCatcherArnie"}}}},
    -- (Officer Dirk at 5,6: a talk-only script like Keith's - night only)
    {section = 3, name = "Route 35 - Officer Dirk (night)", done = "EVENT_BEAT_OFFICER_DIRK", optional = true,
        actions = {{talk = {"Route35", "TrainerOfficerDirk", times = {"NITE"}}}}},

    -- National Park, from the Route 35 gate (10,47) to the Route 36 gate
    -- (33,18): all four spin out in the wide grass, none in the way - the
    -- east side (columns 30-33) goes round them. Money and EXP.
    {section = 3, name = "National Park - Pokefan Beverly", done = "EVENT_BEAT_POKEFANF_BEVERLY", optional = true,
        actions = {{talk = {"NationalPark", "TrainerPokefanfBeverly1"}}}},
    {section = 3, name = "National Park - Schoolboy Jack", done = "EVENT_BEAT_SCHOOLBOY_JACK", optional = true,
        actions = {{talk = {"NationalPark", "TrainerSchoolboyJack1"}}}},
    {section = 3, name = "National Park - Lass Krise", done = "EVENT_BEAT_LASS_KRISE", optional = true,
        actions = {{talk = {"NationalPark", "TrainerLassKrise"}}}},
    {section = 3, name = "National Park - Pokefan William", done = "EVENT_BEAT_POKEFANM_WILLIAM", optional = true,
        actions = {{talk = {"NationalPark", "TrainerPokefanmWilliam"}}}},

    -- Route 36's west part, through the National Park gate (or Route 35's
    -- Cut tree): Psychic Mark (20,13, facing right, sight 3) is passed by
    -- the grass at 24,12-13; Schoolboy Alan (31,14, facing left, sight 5)
    -- by row 15. The Sudowoodo (35,9) walls the rest till after Whitney.
    {section = 3, name = "Route 36 - Psychic Mark", done = "EVENT_BEAT_PSYCHIC_MARK", optional = true,
        actions = {{talk = {"Route36", "TrainerPsychicMark"}}}},
    -- (his calls give a Fire Stone - data/callers.lua takes his number)
    {section = 3, name = "Route 36 - Schoolboy Alan", done = "EVENT_BEAT_SCHOOLBOY_ALAN", optional = true,
        actions = {{talk = {"Route36", "TrainerSchoolboyAlan1"}}}},

    -- Whitney's gym trainers, not Whitney: her win sets all four flags.
    -- Carrie's line (10-13,13) is the only way to Whitney; the Beauties are
    -- off the path; Bridget faces left with sight 1.
    {section = 3, name = "Goldenrod Gym - Lass Carrie (not Whitney)", done = "EVENT_BEAT_LASS_CARRIE",
        actions = {{talk = {"GoldenrodGym", "TrainerLassCarrie"}}}},
    {section = 3, name = "Goldenrod Gym - Lass Bridget (not Whitney)", done = "EVENT_BEAT_LASS_BRIDGET",
        actions = {{talk = {"GoldenrodGym", "TrainerLassBridget"}}}},
    {section = 3, name = "Goldenrod Gym - Beauty Victoria (not Whitney)", done = "EVENT_BEAT_BEAUTY_VICTORIA",
        actions = {{talk = {"GoldenrodGym", "TrainerBeautyVictoria"}}}},
    {section = 3, name = "Goldenrod Gym - Beauty Samantha (not Whitney)", done = "EVENT_BEAT_BEAUTY_SAMANTHA",
        actions = {{talk = {"GoldenrodGym", "TrainerBeautySamantha"}}}},

    -- Whitney, after section 3's hunt and evolving (Miltank, Lv 20: Lv 22).
    -- Her win sets EVENT_BEAT_WHITNEY and EVENT_MADE_WHITNEY_CRY - no badge,
    -- no TM, just "You meanie". Its own step: with done = TM45, a restart
    -- after the win would train "next" for Morty. (The training map is a
    -- placeholder - the best-EXP rule picks the real one.)
    {section = 3, name = "Goldenrod Gym - Whitney (the fight)", done = "EVENT_BEAT_WHITNEY", leader = true,
        actions = {{train = {map = "Route34", level = "next"}}, {heal = true},
            {talk = {"GoldenrodGym", "GoldenrodGymWhitneyScript"}}}},

    -- Then she stops crying: the coord event at 8,5 (live only while
    -- wGoldenrodGymSceneID 0xD991 is 1; the only way out of her alcove) -
    -- Bridget walks up, the scene goes back to 0. Talking to her again sets
    -- ENGINE_PLAINBADGE and gives TM45 Attract, with no question. The
    -- section's gym flag: her win alone leaves the badge for later.
    {section = 3, name = "Goldenrod Gym - Whitney stops crying (the Plain Badge, TM45)", done = "EVENT_GOT_TM45_ATTRACT", leader = true,
        actions = {{scene = {"GoldenrodGym", 8, 5}}, {talk = {"GoldenrodGym", "GoldenrodGymWhitneyScript"}}}},

    -- ------------------------------------------------ section 4: to Morty
    -- (Whitney's Plain Badge to Morty's Fog Badge - docs/section4_draft.md,
    -- from the vanilla disassembly. The Sudowoodo at Route36 35,9 splits
    -- Route 36: the National Park side (Floria at 33,12; the tree faced from
    -- 35,10 looking up), the Route 37 side (34,9) and the Violet side (36,9).
    -- Decided 12-05: Rock Smash on whoever can learn it (a TM - the starter
    -- may carry it), Surf taught after Morty (it needs the Fog Badge), Olivine
    -- stays in section 5, Mt. Mortar with Pryce, Raikou/Entei with the
    -- one-time roamers later.)

    -- The Squirtbottle needs, in this order (GoldenrodFlowerShop.asm
    -- FlowerShopTeacherScript): EVENT_MET_FLORIA (Route 36), then
    -- EVENT_TALKED_TO_FLORIA_AT_FLOWER_SHOP, then the Plain Badge.
    {section = 4, name = "Route 36 - Floria (the wiggly tree)", game = "crystal", done = "EVENT_MET_FLORIA",
        actions = {{talk = {"Route36", "Route36FloriaScript"}}}},
    {section = 4, name = "Goldenrod Flower Shop - Floria", game = "crystal", done = "EVENT_TALKED_TO_FLORIA_AT_FLOWER_SHOP",
        actions = {{talk = {"GoldenrodFlowerShop", "FlowerShopFloriaScript"}}}},
    {section = 4, name = "Goldenrod Flower Shop - the Squirtbottle", done = "EVENT_GOT_SQUIRTBOTTLE",
        actions = {{talk = {"GoldenrodFlowerShop", "FlowerShopTeacherScript"}}}},

    -- The Sudowoodo (Route36.asm SudowoodoScript): A with the Squirtbottle,
    -- "Use SQUIRTBOTTLE?" YES, a Lv 20 wild battle - soft-reset at the tree
    -- for a shiny (soft_reset.lua STATICS.sudowoodo). EVENT_FOUGHT_SUDOWOODO
    -- whatever the end.
    {section = 4, name = "Route 36 - the Sudowoodo (soft-reset for a shiny)", done = "EVENT_FOUGHT_SUDOWOODO",
        actions = {{static = "sudowoodo"}}},

    -- (the fisher at 44,9 facing left; needs EVENT_FOUGHT_SUDOWOODO, no
    -- question. Goldenrod Dept Store 5F sells TM08 from then on.)
    {section = 4, name = "Route 36 - TM08 Rock Smash", done = "EVENT_GOT_TM08_ROCK_SMASH",
        actions = {{talk = {"Route36", "Route36RockSmashGuyScript"}}}},
    -- (field use needs no badge - overworld.asm HasRockSmash. Sentret/Furret
    -- and Slowpoke can't learn it: data/tms.lua teach_field_tm picks who can)
    {section = 4, name = "Teach Rock Smash", done = {knows = "ROCK_SMASH"},
        actions = {{teachTm = "ROCK_SMASH"}}},

    -- Route 37: Psychic Greg spins beside the only tile north (7,6).
    {section = 4, name = "Route 37 - Psychic Greg", done = "EVENT_BEAT_PSYCHIC_GREG",
        actions = {{talk = {"Route37", "TrainerPsychicGreg"}}}},
    {section = 4, name = "Route 37 - Twins Ann & Anne", done = "EVENT_BEAT_TWINS_ANN_AND_ANNE", optional = true,
        actions = {{talk = {"Route37", "TrainerTwinsAnnandanne1"}}}},
    {section = 4, name = "Route 37 - to Ecruteak City (in front of the Pokemon Center)", done = {flypoint = 22},
        actions = {{go = {"EcruteakCity", 23, 28}}}},

    -- Bill: the first time inside Ecruteak's Center (scene 0, by itself) -
    -- clears EVENT_MET_BILL (he's home in Goldenrod then), scene 0xD999 0 -> 1.
    {section = 4, name = "Ecruteak Pokemon Center - Bill", done = {scene = {0xD999, 0}, flag = "EVENT_GOT_SQUIRTBOTTLE"},
        actions = {{go = {"EcruteakPokecenter1F", 4, 6}}}},
    -- Bill's Eevee in Goldenrod (BillsFamilysHouse.asm BillScript): a gift,
    -- soft-reset for a shiny (soft_reset.lua GIFTS.eevee). A walk back south.
    {section = 4, name = "Goldenrod - Bill's Eevee (soft-reset for a shiny)", done = "EVENT_GOT_EEVEE",
        actions = {{go = {"BillsFamilysHouse", 3, 5}}, {room = 1}, {gift = "eevee"}}},

    -- The Burned Tower, 1F: Eusine's scene on entry, then the rival on the
    -- coord event 11,9 - the fight, the earthquake, the fall to B1F.
    {section = 4, name = "Burned Tower 1F - the rival, the fall", game = "crystal", done = "EVENT_HOLE_IN_BURNED_TOWER",
        actions = {{scene = {"BurnedTower1F", 11, 9}}}},
    -- B1F: the coord event 10,6 releases the beasts and opens Morty's gym.
    {section = 4, name = "Burned Tower B1F - the legendary beasts", game = "crystal", done = "EVENT_RELEASED_THE_BEASTS",
        actions = {{scene = {"BurnedTowerB1F", 10, 6}}}},
    -- (then Eusine appears at 10,12 - the only way down from the beasts'
    -- room (10,11 -> 10,12) - and stays till he's talked to; he walks off and
    -- disappears, which sets EVENT_EUSINE_IN_BURNED_TOWER again (set from the
    -- game's start: done before the beasts too, so only ever run right after
    -- them). The stock-take, 2026-12-05: "no route" out of B1F three times.)
    -- Gold/Silver (pokegold maps/BurnedTower1F.asm): the rival's scene runs on
    -- walking in (wBurnedTower1FSceneID D9A7 0 -> 1 after it); the holes are
    -- open from the start. B1F's beasts: the coord event at 9,5.
    {section = 4, name = "Burned Tower 1F - the rival", game = "gs", done = {scene = {0xD9A7, 0}, flag = "EVENT_GOT_EEVEE"},
        actions = {{go = {"BurnedTower1F", 9, 14}}}},
    -- (Gold/Silver: the beasts' room is only reached by the hole at 1F 10,7
    -- (lands on B1F 10,8); 1F's north half is walled off by the Rock Smash
    -- rocks at 4,3 and 16,13 - smash 4,3 from 4,4, then 4,2 > 4,1 > 10,1 >
    -- down into the hole. pokegold maps/BurnedTower1F.asm, B1F.asm; the Gold
    -- run, 2026-12-13: "no way there" three times)
    {section = 4, name = "Burned Tower B1F - the legendary beasts", game = "gs", done = "EVENT_RELEASED_THE_BEASTS",
        actions = {{go = {"BurnedTower1F", 4, 4, "Up"}}, {smash = "Up"},
            {path = {"BurnedTower1F", {{4, 2}, {4, 1}, {10, 1}, {10, 7}}}},
            {scene = {"BurnedTowerB1F", 9, 5}}}},
    {section = 4, name = "Burned Tower B1F - Eusine (in the way out)", game = "crystal", done = "EVENT_EUSINE_IN_BURNED_TOWER",
        actions = {{talk = {"BurnedTowerB1F", "BurnedTowerB1FEusine"}}}},

    -- The Dance Theater: five Kimono Girls (sight 0 - talked to), then the
    -- gentleman's HM03 Surf (the five flags only). Surf is taught after
    -- Morty - it can't be used before the Fog Badge.
    {section = 4, name = "Dance Theater - Kimono Girl Naoko", done = "EVENT_BEAT_KIMONO_GIRL_NAOKO",
        actions = {{talk = {"DanceTheater", "TrainerKimonoGirlNaoko"}}}},
    {section = 4, name = "Dance Theater - Kimono Girl Sayo", done = "EVENT_BEAT_KIMONO_GIRL_SAYO",
        actions = {{talk = {"DanceTheater", "TrainerKimonoGirlSayo"}}}},
    {section = 4, name = "Dance Theater - Kimono Girl Zuki", done = "EVENT_BEAT_KIMONO_GIRL_ZUKI",
        actions = {{talk = {"DanceTheater", "TrainerKimonoGirlZuki"}}}},
    {section = 4, name = "Dance Theater - Kimono Girl Kuni", done = "EVENT_BEAT_KIMONO_GIRL_KUNI",
        actions = {{talk = {"DanceTheater", "TrainerKimonoGirlKuni"}}}},
    {section = 4, name = "Dance Theater - Kimono Girl Miki", done = "EVENT_BEAT_KIMONO_GIRL_MIKI",
        actions = {{talk = {"DanceTheater", "TrainerKimonoGirlMiki"}}}},
    {section = 4, name = "Dance Theater - HM03 Surf", done = "EVENT_GOT_HM03_SURF",
        actions = {{talk = {"DanceTheater", "DanceTheaterSurfGuy"}}}},
    {section = 4, name = "Ecruteak - the Itemfinder", done = "EVENT_GOT_ITEMFINDER", optional = true,
        actions = {{talk = {"EcruteakItemfinderHouse", "EcruteakItemfinderGuy"}}}},

    -- Morty's gym: a floor of pits (warps back to 4,14) - the planner keeps
    -- to the floor; 6,4 (a pit with no warp) is a wall (world.lua M.WALLS).
    -- Ping, Jeffrey and Martha stand on the only way; Grace can be passed.
    {section = 4, name = "Ecruteak Gym - Sage Ping (not Morty)", done = "EVENT_BEAT_SAGE_PING",
        actions = {{talk = {"EcruteakGym", "TrainerSagePing"}}}},
    {section = 4, name = "Ecruteak Gym - Sage Jeffrey (not Morty)", done = "EVENT_BEAT_SAGE_JEFFREY",
        actions = {{talk = {"EcruteakGym", "TrainerSageJeffrey"}}}},
    {section = 4, name = "Ecruteak Gym - Medium Martha (not Morty)", done = "EVENT_BEAT_MEDIUM_MARTHA",
        actions = {{talk = {"EcruteakGym", "TrainerMediumMartha"}}}},
    {section = 4, name = "Ecruteak Gym - Medium Grace (not Morty)", done = "EVENT_BEAT_MEDIUM_GRACE", optional = true,
        actions = {{talk = {"EcruteakGym", "TrainerMediumGrace"}}}},
    -- Morty after the section's hunt (top Lv 25: "next" = Lv 27). One talk:
    -- the fight, EVENT_BEAT_MORTY and the Fog Badge, TM30 Shadow Ball.
    {section = 4, name = "Ecruteak Gym - Morty (the Fog Badge)", done = "EVENT_BEAT_MORTY", leader = true,
        actions = {{train = {map = "Route37", level = "next"}}, {heal = true},
            {talk = {"EcruteakGym", "EcruteakGymMortyScript"}}}},

    -- ------------------------------------------------ section 5: to Chuck
    -- (Morty's Fog Badge to Chuck's Storm Badge - docs/section5_draft.md, from
    -- the vanilla disassembly. Decided 12-06: Surf-opened old ground here
    -- (the Ruins strip, Union Cave B2F, Dark Cave's Blackthorn pocket);
    -- Slowpoke Well B2F later (its boulder); Tauros/Miltank hold up Chuck;
    -- no Route 27; no SHUCKIE (nicknamed - Shuckle comes by Rock Smash);
    -- the Lighthouse and the SecretPotion here; Lapras with the one-time
    -- Pokemon later.)

    -- (the Fog Badge is in: Surf can be used now - to the HM slave)
    {section = 5, name = "Teach Surf to the HM slave", done = {knows = "SURF"},
        actions = {{teachHm = "SURF"}}},

    -- Route 38 / 39: the trainers on the only way west.
    {section = 5, name = "Route 38 - Beauty Valerie", done = "EVENT_BEAT_BEAUTY_VALERIE",
        actions = {{talk = {"Route38", "TrainerBeautyValerie"}}}},
    {section = 5, name = "Route 38 - Beauty Olivia", game = "crystal", done = "EVENT_BEAT_BEAUTY_OLIVIA",
        actions = {{talk = {"Route38", "TrainerBeautyOlivia"}}}},
    {section = 5, name = "Route 39 - Pokefan Derek", done = "EVENT_BEAT_POKEFANM_DEREK",
        actions = {{talk = {"Route39", "TrainerPokefanmDerek"}}}},

    -- Olivine's rival (coord events 13,12 / 13,13, scene 0 - wOlivineCitySceneID
    -- 0xD994 0 -> 1): a talk, no battle; the only way south.
    {section = 5, name = "Olivine City - the rival walks past", done = {scene = {0xD994, 0}, flag = "EVENT_BEAT_MORTY"},
        actions = {{scene = {"OlivineCity", 13, 12}}}},
    {section = 5, name = "Olivine City (in front of the Pokemon Center)", done = {flypoint = 21},
        actions = {{go = {"OlivineCity", 13, 22}}}},
    {section = 5, name = "Olivine - the Good Rod", done = "EVENT_GOT_GOOD_ROD",
        actions = {{talk = {"OlivineGoodRodHouse", "GoodRodGuru"}}}},
    {section = 5, name = "Olivine Cafe - HM04 Strength", done = "EVENT_GOT_HM04_STRENGTH",
        actions = {{talk = {"OlivineCafe", "OlivineCafeStrengthSailorScript"}}}},
    {section = 5, name = "Teach Strength to the HM slave", done = {knows = "STRENGTH"},
        actions = {{teachHm = "STRENGTH"}}},

    -- The Lighthouse: four trainers on the only way up (the way drops through
    -- 4F's pit at 8,3), then Jasmine explains Amphy's sickness - that opens
    -- the Pharmacy's SecretPotion.
    {section = 5, name = "Lighthouse 2F - Gentleman Alfred", done = "EVENT_BEAT_GENTLEMAN_ALFRED",
        actions = {{talk = {"OlivineLighthouse2F", "TrainerGentlemanAlfred"}}}},
    {section = 5, name = "Lighthouse 3F - Gentleman Preston", done = "EVENT_BEAT_GENTLEMAN_PRESTON",
        actions = {{talk = {"OlivineLighthouse3F", "TrainerGentlemanPreston"}}}},
    {section = 5, name = "Lighthouse 4F - Lass Connie", done = "EVENT_BEAT_LASS_CONNIE",
        actions = {{talk = {"OlivineLighthouse4F", "TrainerLassConnie"}}}},
    {section = 5, name = "Lighthouse 5F - Sailor Ernest", done = "EVENT_BEAT_SAILOR_ERNEST",
        actions = {{talk = {"OlivineLighthouse5F", "TrainerSailorErnest"}}}},
    {section = 5, name = "Lighthouse 6F - Jasmine (Amphy is sick)", done = "EVENT_JASMINE_EXPLAINED_AMPHYS_SICKNESS",
        actions = {{talk = {"OlivineLighthouse6F", "OlivineLighthouseJasmine"}}}},

    -- To Cianwood by Surf: Route 40 (on the water from 6,11), Route 41, in
    -- front of Cianwood's Center (the fly point is set walking in).
    {section = 5, name = "Route 40, Route 41 - surf to Cianwood (in front of the Pokemon Center)", done = {flypoint = 19},
        actions = {{go = {"CianwoodCity", 23, 44}}}},
    {section = 5, name = "Cianwood Pharmacy - the SecretPotion", done = "EVENT_GOT_SECRETPOTION_FROM_PHARMACY",
        actions = {{talk = {"CianwoodPharmacy", "CianwoodPharmacist"}}}},
    -- (Suicune runs, then Eusine's battle - flag and scene set before it)
    {section = 5, name = "Cianwood - Suicune and Eusine", game = "crystal", done = "EVENT_FOUGHT_EUSINE",
        actions = {{scene = {"CianwoodCity", 11, 16}}}},

    -- Chuck's gym: three boulders wall rows 6-7. Pushes (a search on the
    -- collision grid): Up from 3,8, Up from 5,8, Left from 5,7 - then 4,7 up
    -- past Lung to Chuck. A re-entry puts them back: the leader step pushes
    -- again.
    {section = 5, name = "Cianwood Gym - Blackbelt Yoshi (not Chuck)", done = "EVENT_BEAT_BLACKBELT_YOSHI",
        actions = {{talk = {"CianwoodGym", "TrainerBlackbeltYoshi"}}}},
    {section = 5, name = "Cianwood Gym - Blackbelt Lao (not Chuck)", done = "EVENT_BEAT_BLACKBELT_LAO",
        actions = {{talk = {"CianwoodGym", "TrainerBlackbeltLao"}}}},
    {section = 5, name = "Cianwood Gym - Blackbelt Nob (not Chuck)", done = "EVENT_BEAT_BLACKBELT_NOB",
        actions = {{talk = {"CianwoodGym", "TrainerBlackbeltNob"}}}},
    {section = 5, name = "Cianwood Gym - Blackbelt Lung (not Chuck)", done = "EVENT_BEAT_BLACKBELT_LUNG",
        actions = {{strength = {"CianwoodGym", {{3, 8, "Up"}, {5, 8, "Up"}, {5, 7, "Left"}}}},
            {talk = {"CianwoodGym", "TrainerBlackbeltLung"}}}},
    -- Chuck (top Lv 30: "next" = Lv 32). One talk: his boulder scene, the
    -- fight, the Storm Badge, TM01 DynamicPunch.
    {section = 5, name = "Cianwood Gym - Chuck (the Storm Badge)", done = "EVENT_BEAT_CHUCK", leader = true,
        actions = {{train = {map = "Route38", level = "next"}}, {heal = true},
            {strength = {"CianwoodGym", {{3, 8, "Up"}, {5, 8, "Up"}, {5, 7, "Left"}}}},
            {talk = {"CianwoodGym", "CianwoodGymChuckScript"}}}},

    -- ------------------------------------------------ section 6: to Jasmine
    -- (Chuck's Storm Badge to Jasmine's Mineral Badge: HM02 Fly from Chuck's
    -- wife (CianwoodCity.asm CianwoodCityChucksWife, needs EVENT_BEAT_CHUCK;
    -- not taught yet - neither HM slave can learn it, and Surf brings it
    -- back), the SecretPotion to Jasmine (OlivineLighthouse6F.asm: YES to
    -- "that medicine cure / AMPHY?" - EVENT_JASMINE_RETURNED_TO_GYM, she's in
    -- her gym then), Jasmine. No gym trainers; nothing new to catch - the
    -- Whirl Islands need Whirlpool (Pryce's badge).)
    {section = 6, name = "Cianwood - Chuck's wife's HM02 Fly", done = "EVENT_GOT_HM02_FLY",
        actions = {{talk = {"CianwoodCity", "CianwoodCityChucksWife"}}}},
    {section = 6, name = "Lighthouse 6F - the SecretPotion for Amphy", done = "EVENT_JASMINE_RETURNED_TO_GYM",
        actions = {{talk = {"OlivineLighthouse6F", "OlivineLighthouseJasmine"}}}},
    -- Jasmine (top Lv 35 Steelix: "next" = Lv 37). One talk: the fight, the
    -- Mineral Badge, TM23 Iron Tail.
    {section = 6, name = "Olivine Gym - Jasmine (the Mineral Badge)", done = "EVENT_BEAT_JASMINE", leader = true,
        actions = {{train = {map = "Route38", level = "next"}}, {heal = true},
            {talk = {"OlivineGym", "OlivineGymJasmineScript"}}}},

    -- ------------------------------------------------ section 7: to Pryce
    -- (Jasmine's Mineral Badge to Pryce's Glacier Badge - docs/section7_draft.md:
    -- Route 42, Mahogany, Route 43, the Lake of Rage and the Red Gyarados,
    -- Lance, the Rocket Hideout, Pryce's ice floor. The order is forced:
    -- Lance comes after the Red Gyarados, the Hideout after Lance, Pryce's
    -- gym after the Hideout (a fisher stands in its door till then).
    -- Decided 12-06: the Red Gyarados is caught (always shiny); the three
    -- Electrodes are statics; the trap Voltorbs left; Tyrogue and Mt.
    -- Mortar 2F need Waterfall - later; Whirlpool needs this badge.)
    {section = 7, name = "Route 42 - Suicune runs off", game = "crystal", done = {scene = {0xD99C, 1}, flag = "EVENT_FOUGHT_EUSINE"},
        actions = {{scene = {"Route42", 24, 14}}}},
    {section = 7, name = "Route 42 - Hiker Benjamin", done = "EVENT_BEAT_HIKER_BENJAMIN",
        actions = {{talk = {"Route42", "TrainerHikerBenjamin"}}}},
    {section = 7, name = "Route 42 - Pokemaniac Shane", done = "EVENT_BEAT_POKEMANIAC_SHANE", optional = true,
        actions = {{talk = {"Route42", "TrainerPokemaniacShane"}}}},
    {section = 7, name = "Route 42 - to Mahogany Town (in front of the Pokemon Center)", done = {flypoint = 23},
        actions = {{go = {"MahoganyTown", 15, 14}}}},
    -- (Route 43's toll gate is a wall till the Hideout - world.lua WALLS_UNTIL)
    {section = 7, name = "Route 43 - Pokemaniac Brent", done = "EVENT_BEAT_POKEMANIAC_BRENT", optional = true,
        actions = {{talk = {"Route43", "TrainerPokemaniacBrent"}}}},
    {section = 7, name = "Route 43 - to the Lake of Rage", done = {flypoint = 24},
        actions = {{go = {"LakeOfRage", 21, 29}}}},
    -- The Red Gyarados: always shiny - caught (soft_reset.lua STATICS.redGyarados;
    -- a failed catch is reset). Then the Red Scale and Lance.
    {section = 7, name = "Lake of Rage - the Red Gyarados (always shiny: catch it)", done = "EVENT_LAKE_OF_RAGE_RED_GYARADOS",
        actions = {{room = 1}, {static = "redGyarados"}}},
    {section = 7, name = "Lake of Rage - Lance", done = "EVENT_DECIDED_TO_HELP_LANCE",
        actions = {{talk = {"LakeOfRage", "LakeOfRageLanceScript"}}}},
    -- (walking into the Mart: Lance's Dragonite uncovers the stairs at 7,3 -
    -- world.lua WARP_FORCE)
    {section = 7, name = "Mahogany Mart - Lance finds the stairs", done = "EVENT_UNCOVERED_STAIRCASE_IN_MAHOGANY_MART",
        actions = {{go = {"MahoganyMart1F", 5, 5}}}},

    -- The Hideout B1F: the cameras' battles on the way; the switch (read
    -- from 19,12 facing up) past Scientist Jed turns them off.
    {section = 7, name = "Rocket Hideout B1F - Scientist Jed", done = "EVENT_BEAT_SCIENTIST_JED",
        actions = {{talk = {"TeamRocketBaseB1F", "TrainerScientistJed"}}}},
    {section = 7, name = "Rocket Hideout B1F - the camera switch", done = "EVENT_TURNED_OFF_SECURITY_CAMERAS",
        actions = {{read = {"TeamRocketBaseB1F", 19, 12, "Up"}}}},
    {section = 7, name = "Rocket Hideout B2F - Lance heals you", done = "EVENT_LANCE_HEALED_YOU_IN_TEAM_ROCKET_BASE",
        actions = {{scene = {"TeamRocketBaseB2F", 5, 14}}}},
    {section = 7, name = "Rocket Hideout B2F - Grunt (Venonat)", done = "EVENT_BEAT_ROCKET_GRUNTM_19",
        actions = {{talk = {"TeamRocketBaseB2F", "TrainerGruntM19"}}}},
    -- B3F: Lance's passwords talk on entry; each tail password is said on a
    -- SECOND talk after the grunt's battle.
    {section = 7, name = "Rocket Hideout B3F - Lance's passwords talk", done = "EVENT_TEAM_ROCKET_BASE_B3F_LANCE_PASSWORDS",
        actions = {{go = {"TeamRocketBaseB3F", 26, 15}}}},
    {section = 7, name = "Rocket Hideout B3F - Grunt (Slowpoke tail)", done = "EVENT_BEAT_ROCKET_GRUNTF_5",
        actions = {{talk = {"TeamRocketBaseB3F", "SlowpokeTailGrunt"}}}},
    {section = 7, name = "Rocket Hideout B3F - password SLOWPOKETAIL", done = "EVENT_LEARNED_SLOWPOKETAIL",
        actions = {{talk = {"TeamRocketBaseB3F", "SlowpokeTailGrunt"}}}},
    {section = 7, name = "Rocket Hideout B3F - Scientist Mitch", done = "EVENT_BEAT_SCIENTIST_MITCH",
        actions = {{talk = {"TeamRocketBaseB3F", "TrainerScientistMitch"}}}},
    {section = 7, name = "Rocket Hideout B3F - Grunt (Raticate tail)", done = "EVENT_BEAT_ROCKET_GRUNTM_28",
        actions = {{talk = {"TeamRocketBaseB3F", "RaticateTailGrunt"}}}},
    {section = 7, name = "Rocket Hideout B3F - password RATICATETAIL", done = "EVENT_LEARNED_RATICATE_TAIL",
        actions = {{talk = {"TeamRocketBaseB3F", "RaticateTailGrunt"}}}},
    {section = 7, name = "Rocket Hideout B2F - Grunt (Rattata, Zubat, Rattata)", done = "EVENT_BEAT_ROCKET_GRUNTM_18",
        actions = {{talk = {"TeamRocketBaseB2F", "TrainerGruntM18"}}}},
    {section = 7, name = "Rocket Hideout B3F - the rival shoves past", done = {scene = {0xD9B4, 1}, flag = "EVENT_TEAM_ROCKET_BASE_B3F_LANCE_PASSWORDS"},
        actions = {{scene = {"TeamRocketBaseB3F", 8, 10}}}},
    -- (the office door: read from 10,10 facing up - floor once open, world.lua OPEN_IF)
    {section = 7, name = "Rocket Hideout B3F - open the office door", done = "EVENT_OPENED_DOOR_TO_GIOVANNIS_OFFICE",
        actions = {{read = {"TeamRocketBaseB3F", 10, 10, "Up"}}}},
    {section = 7, name = "Rocket Hideout B3F - the Executive", done = "EVENT_BEAT_ROCKET_EXECUTIVEM_4",
        actions = {{scene = {"TeamRocketBaseB3F", 10, 8}}}},
    {section = 7, name = "Rocket Hideout B3F - Murkrow's password", done = "EVENT_LEARNED_HAIL_GIOVANNI",
        actions = {{talk = {"TeamRocketBaseB3F", "RocketBaseMurkrow"}}}},
    {section = 7, name = "Rocket Hideout B2F - open the transmitter door", done = "EVENT_OPENED_DOOR_TO_ROCKET_HIDEOUT_TRANSMITTER",
        actions = {{read = {"TeamRocketBaseB2F", 14, 13, "Up"}}}},
    {section = 7, name = "Rocket Hideout B2F - the Executive (Arbok, Gloom, Murkrow)", done = "EVENT_BEAT_ROCKET_EXECUTIVEF_2",
        actions = {{scene = {"TeamRocketBaseB2F", 14, 11}}}},
    -- The three Electrodes: wild battles - statics (soft-reset for a shiny);
    -- after the third Lance gives HM06 Whirlpool in the same script.
    {section = 7, name = "Rocket Hideout B2F - Electrode 1", done = "EVENT_TEAM_ROCKET_BASE_B2F_ELECTRODE_1",
        -- (no {room = 1}: a wild catch with a full party goes to the box,
        -- and the Hideout's scenes keep the bot from a Center - it looped
        -- there, 2026-12-06)
        actions = {{static = "electrode1"}}},
    {section = 7, name = "Rocket Hideout B2F - Electrode 2", done = "EVENT_TEAM_ROCKET_BASE_B2F_ELECTRODE_2",
        actions = {{static = "electrode2"}}},
    {section = 7, name = "Rocket Hideout B2F - Electrode 3 (Lance: HM06 Whirlpool)", done = "EVENT_TEAM_ROCKET_BASE_B2F_ELECTRODE_3",
        actions = {{static = "electrode3"}}},
    {section = 7, name = "Route 43 gate - TM36 Sludge Bomb", done = "EVENT_GOT_TM36_SLUDGE_BOMB", optional = true,
        actions = {{talk = {"Route43Gate", "OfficerScript_GuardWithSludgeBomb"}}}},

    -- Pryce's gym: ice ($23) - each press slides till something stops it
    -- (a search over the collision grid, objects as stoppers). Roxanne and
    -- Douglas stand on the only way.
    {section = 7, name = "Mahogany Gym - Skier Roxanne (not Pryce)", done = "EVENT_BEAT_SKIER_ROXANNE",
        actions = {{ice = {"MahoganyGym", {{"Up", 4, 16}, {"Up", 4, 15}, {"Up", 4, 14}, {"Up", 4, 7}}, {4, 17}}},
            {talk = {"MahoganyGym", "TrainerSkierRoxanne"}}}},
    {section = 7, name = "Mahogany Gym - Boarder Douglas (not Pryce)", done = "EVENT_BEAT_BOARDER_DOUGLAS",
        actions = {{ice = {"MahoganyGym", {{"Up", 4, 16}, {"Up", 4, 15}, {"Up", 4, 14}, {"Up", 4, 7}, {"Left", 2, 7}, {"Up", 2, 5}}, {4, 17}}},
            {talk = {"MahoganyGym", "TrainerBoarderDouglas"}}}},
    -- Pryce (top Lv 31: "next" = Lv 33). One talk: the fight, the Glacier
    -- Badge (the Radio Tower takeover starts, Route 44 opens), TM16 Icy Wind.
    {section = 7, name = "Mahogany Gym - Pryce (the Glacier Badge)", done = "EVENT_BEAT_PRYCE", leader = true,
        actions = {{train = {map = "Route42", level = "next"}}, {heal = true},
            {ice = {"MahoganyGym", {{"Up", 4, 16}, {"Up", 4, 15}, {"Up", 4, 14}, {"Up", 4, 7}, {"Left", 2, 7}, {"Up", 2, 5},
                {"Right", 6, 5}, {"Down", 6, 13}, {"Left", 3, 13}, {"Up", 3, 4}, {"Right", 5, 4}}, {4, 17}}},
            {talk = {"MahoganyGym", "MahoganyGymPryceScript"}}}},

    -- ------------------------------------------------ section 8: to Clair
    -- (Pryce's Glacier Badge to the Rising Badge and the Dratini -
    -- docs/section8_draft.md: the Radio Tower takeover (Clair's door is
    -- blocked till it's cleared), the Underground and its switch puzzle,
    -- Route 44, the Ice Path (ice, four boulders into holes, HM07), Blackthorn,
    -- Clair's gym (two boulders), the Dragon's Den (Whirlpool) and the test.
    -- Decided 12-06: the Kingler HM slave takes Whirlpool; Waterfall,
    -- Tyrogue and Mt. Mortar 2F in section 9; Slowbro by evolving; optional
    -- trainers skipped; the section ends with the Dratini (EVENT_GOT_DRATINI).)
    {section = 8, name = "Radio Tower 1F - Grunt", done = "EVENT_BEAT_ROCKET_GRUNTM_3",
        actions = {{talk = {"RadioTower1F", "TrainerGruntM3"}}}},
    {section = 8, name = "Radio Tower 2F - Grunt (by the stairs)", done = "EVENT_BEAT_ROCKET_GRUNTM_4",
        actions = {{talk = {"RadioTower2F", "TrainerGruntM4"}}}},
    {section = 8, name = "Radio Tower 2F - Grunt (girl)", done = "EVENT_BEAT_ROCKET_GRUNTF_2",
        actions = {{talk = {"RadioTower2F", "TrainerGruntF2"}}}},
    {section = 8, name = "Radio Tower 3F - Grunt", done = "EVENT_BEAT_ROCKET_GRUNTM_7",
        actions = {{talk = {"RadioTower3F", "TrainerGruntM7"}}}},
    {section = 8, name = "Radio Tower 3F - Scientist Marc", done = "EVENT_BEAT_SCIENTIST_MARC",
        actions = {{talk = {"RadioTower3F", "TrainerScientistMarc"}}}},
    {section = 8, name = "Radio Tower 4F - Grunt", done = "EVENT_BEAT_ROCKET_GRUNTM_10",
        actions = {{talk = {"RadioTower4F", "TrainerGruntM10"}}}},
    {section = 8, name = "Radio Tower 4F - Scientist Rich", done = "EVENT_BEAT_SCIENTIST_RICH",
        actions = {{talk = {"RadioTower4F", "TrainerScientistRich"}}}},
    {section = 8, name = "Radio Tower 5F - the fake Director (Basement Key)", done = "EVENT_BEAT_ROCKET_EXECUTIVEM_3",
        actions = {{heal = true}, {scene = {"RadioTower5F", 0, 3}}}},
    -- The Underground: the basement door (read from 18,7 facing up), the
    -- rival on the way west, the switches 3, 2, 1 (the order matters: doors
    -- keep their state), then the fixed walk to the Warehouse (the planner
    -- can't see the switch doors).
    {section = 8, name = "Goldenrod Underground - unlock the basement door", done = "EVENT_USED_BASEMENT_KEY",
        actions = {{read = {"GoldenrodUnderground", 18, 7, "Up"}}}},
    {section = 8, name = "Goldenrod Underground - the rival", done = {scene = {0xD9B5, 0}, flag = "EVENT_USED_BASEMENT_KEY"},
        actions = {{heal = true}, {scene = {"GoldenrodUndergroundSwitchRoomEntrances", 19, 4}}}},
    {section = 8, name = "Underground switch room - SWITCH 3", done = "EVENT_SWITCH_3", passed = "EVENT_RECEIVED_CARD_KEY",
        actions = {{read = {"GoldenrodUndergroundSwitchRoomEntrances", 2, 2, "Up"}}}},
    {section = 8, name = "Underground switch room - SWITCH 2", done = "EVENT_SWITCH_2", passed = "EVENT_RECEIVED_CARD_KEY",
        actions = {{read = {"GoldenrodUndergroundSwitchRoomEntrances", 10, 2, "Up"}}}},
    {section = 8, name = "Underground switch room - SWITCH 1", done = "EVENT_SWITCH_1", passed = "EVENT_RECEIVED_CARD_KEY",
        actions = {{read = {"GoldenrodUndergroundSwitchRoomEntrances", 16, 2, "Up"}}}},
    {section = 8, name = "Underground switch room - to the Warehouse",
        actions = {{path = {"GoldenrodUndergroundSwitchRoomEntrances", {{16, 5}, {3, 5}, {3, 9}, {10, 9}, {10, 13}, {20, 13},
            {20, 12}, {22, 12}, {22, 10}}}}}},
    {section = 8, name = "Underground Warehouse - Grunt (south)", done = "EVENT_BEAT_ROCKET_GRUNTM_14",
        actions = {{talk = {"GoldenrodUndergroundWarehouse", "TrainerGruntM14"}}}},
    {section = 8, name = "Underground Warehouse - Grunt (middle)", done = "EVENT_BEAT_ROCKET_GRUNTM_24",
        actions = {{talk = {"GoldenrodUndergroundWarehouse", "TrainerGruntM24"}}}},
    {section = 8, name = "Underground Warehouse - Grunt (north)", done = "EVENT_BEAT_ROCKET_GRUNTM_15",
        actions = {{talk = {"GoldenrodUndergroundWarehouse", "TrainerGruntM15"}}}},
    {section = 8, name = "Underground Warehouse - the Director (Card Key)", done = "EVENT_RECEIVED_CARD_KEY",
        actions = {{talk = {"GoldenrodUndergroundWarehouse", "GoldenrodUndergroundWarehouseDirectorScript"}}}},
    -- (the way out: the EMERGENCY switch opens a way back - the Warehouse
    -- load reset the doors)
    {section = 8, name = "Radio Tower 3F - the Card Key shutter", done = "EVENT_USED_THE_CARD_KEY_IN_THE_RADIO_TOWER",
        -- (then out step by step: the planner can't see the doors - "no way
        -- there" from the switch room, 2026-12-06. The EMERGENCY layout
        -- (GoldenrodUndergroundSwitchRoomEntrances.asm .EmergencyPosition)
        -- opens doors 3, 5, 10, 12, 16 on this way - the way in, backwards -
        -- up to the stairs at 23,3 into the Underground.)
        actions = {{read = {"GoldenrodUndergroundSwitchRoomEntrances", 20, 12, "Up"}},
            {path = {"GoldenrodUndergroundSwitchRoomEntrances", {{20, 13}, {10, 13}, {10, 9}, {3, 9}, {3, 5}, {23, 5}, {23, 3}}}},
            {read = {"RadioTower3F", 14, 3, "Up"}}}},
    {section = 8, name = "Radio Tower 3F - Grunt (east)", done = "EVENT_BEAT_ROCKET_GRUNTM_9",
        actions = {{talk = {"RadioTower3F", "TrainerGruntM9"}}}},
    {section = 8, name = "Radio Tower 4F - Executive (Golbat)", done = "EVENT_BEAT_ROCKET_EXECUTIVEM_2",
        actions = {{talk = {"RadioTower4F", "TrainerExecutivem2"}}}},
    {section = 8, name = "Radio Tower 5F - Executive (girl)", done = "EVENT_BEAT_ROCKET_EXECUTIVEF_1",
        actions = {{talk = {"RadioTower5F", "TrainerExecutivef1"}}}},
    {section = 8, name = "Radio Tower 5F - the Rocket boss (Clear Bell)", done = "EVENT_CLEARED_RADIO_TOWER",
        actions = {{heal = true}, {scene = {"RadioTower5F", 16, 5}}}},
    {section = 8, name = "Radio Tower 3F - TM Sunny Day", done = "EVENT_GOT_SUNNY_DAY_FROM_RADIO_TOWER", optional = true,
        actions = {{talk = {"RadioTower3F", "RadioTower3FCooltrainerFScript"}}}},

    {section = 8, name = "Teach Whirlpool to the HM slave", done = {knows = "WHIRLPOOL"},
        actions = {{teachHm = "WHIRLPOOL"}}},

    -- The Ice Path: the ice runs (each slide must end where listed) with the
    -- floor walked between them; HM07 on 1F; four boulders into their holes
    -- on B1F (all four are needed - the B2F boulders below are its stoppers).
    -- (Gold/Silver's 1F has other rocks in the two north ice rooms: its own
    -- slides below - worked out from pokegold's map by a breadth-first
    -- solver that gives Crystal's lists back exactly on Crystal's map. The
    -- Gold run, 2026-12-13: "slid Up to 15,11, not 15,12")
    {section = 8, name = "Ice Path 1F - HM07 Waterfall", game = "gs", done = "EVENT_GOT_HM07_WATERFALL",
        actions = {{ice = {"IcePath1F", {{"Right", 15, 17}, {"Down", 15, 21}, {"Right", 19, 21}, {"Down", 19, 23}, {"Right", 20, 23}}, {13, 17}}},
            {ice = {"IcePath1F", {{"Up", 15, 11}, {"Left", 10, 11}, {"Up", 10, 7}, {"Right", 14, 7}, {"Up", 14, 2}, {"Right", 15, 2},
                {"Down", 15, 6}, {"Left", 11, 6}, {"Up", 11, 5}, {"Left", 4, 5}, {"Down", 4, 8}, {"Right", 7, 8}, {"Down", 7, 11},
                {"Right", 8, 11}, {"Up", 8, 9}, {"Right", 16, 9}}, {15, 14}}},
            {ice = {"IcePath1F", {{"Up", 21, 8}, {"Right", 27, 8}, {"Up", 27, 6}, {"Left", 25, 6}, {"Down", 25, 9}, {"Left", 24, 9},
                {"Up", 24, 7}, {"Right", 30, 7}}, {21, 9}}},
            {talk = {"IcePath1F", "IcePath1FHMWaterfall"}}}},
    {section = 8, name = "Ice Path 1F - down to B1F", game = "gs",
        actions = {{ice = {"IcePath1F", {{"Left", 22, 7}, {"Down", 22, 9}, {"Left", 21, 9}}, {30, 7}}},
            {go = {"IcePathB1F", 3, 14}}}},
    {section = 8, name = "Ice Path 1F - HM07 Waterfall", game = "crystal", done = "EVENT_GOT_HM07_WATERFALL",
        actions = {{ice = {"IcePath1F", {{"Right", 15, 17}, {"Down", 15, 21}, {"Right", 19, 21}, {"Down", 19, 23}, {"Right", 20, 23}}, {13, 17}}},
            {ice = {"IcePath1F", {{"Up", 15, 12}, {"Left", 9, 12}, {"Up", 9, 2}, {"Left", 8, 2}, {"Down", 8, 11}, {"Left", 7, 11},
                {"Up", 7, 3}, {"Left", 2, 3}, {"Down", 2, 5}, {"Right", 11, 5}, {"Down", 11, 8}, {"Right", 16, 8}}, {15, 14}}},
            {ice = {"IcePath1F", {{"Right", 23, 9}, {"Up", 23, 6}, {"Left", 22, 6}, {"Down", 22, 7}, {"Right", 30, 7}}, {21, 9}}},
            {talk = {"IcePath1F", "IcePath1FHMWaterfall"}}}},
    {section = 8, name = "Ice Path 1F - down to B1F", game = "crystal",
        actions = {{ice = {"IcePath1F", {{"Left", 22, 7}, {"Up", 22, 6}, {"Right", 25, 6}, {"Down", 25, 9}, {"Right", 28, 9}, {"Up", 28, 6},
                {"Right", 29, 6}, {"Down", 29, 8}, {"Left", 23, 8}, {"Down", 23, 9}, {"Left", 21, 9}}, {30, 7}}},
            {go = {"IcePathB1F", 3, 14}}}},
    -- (Gold/Silver's B1F has other walls - the boulders and holes are where
    -- Crystal has them, the same pairs, but other pushes and 7,8 last: a
    -- push solver on pokegold's map, which gives Crystal's lists back on
    -- Crystal's map; 2026-12-13)
    {section = 8, name = "Ice Path B1F - boulder into the 5,12 hole", game = "gs", done = "EVENT_BOULDER_IN_ICE_PATH_3",
        actions = {{strength = {"IcePathB1F", {{7, 9, "Right"}, {9, 8, "Down"}, {9, 9, "Down"}, {9, 10, "Down"}, {9, 11, "Down"},
            {9, 12, "Down"}, {9, 13, "Down"}, {10, 15, "Left"}, {9, 15, "Left"}, {8, 15, "Left"}, {6, 16, "Up"}, {7, 14, "Left"},
            {5, 15, "Up"}, {5, 14, "Up"}}}}}},
    {section = 8, name = "Ice Path B1F - boulder into the 12,13 hole", game = "gs", done = "EVENT_BOULDER_IN_ICE_PATH_4",
        actions = {{strength = {"IcePathB1F", {{18, 7, "Left"}, {16, 6, "Down"}, {16, 7, "Down"}, {16, 8, "Down"}, {16, 9, "Down"},
            {15, 11, "Right"}, {17, 10, "Down"}, {17, 11, "Down"}, {18, 13, "Left"}, {17, 13, "Left"}, {16, 13, "Left"},
            {15, 13, "Left"}, {14, 13, "Left"}}}}}},
    {section = 8, name = "Ice Path B1F - boulder into the 11,2 hole", game = "gs", done = "EVENT_BOULDER_IN_ICE_PATH_1",
        actions = {{strength = {"IcePathB1F", {{11, 8, "Up"}, {11, 7, "Up"}, {12, 5, "Left"}, {10, 6, "Up"}, {10, 5, "Up"},
            {10, 4, "Up"}, {9, 2, "Right"}}}}}},
    {section = 8, name = "Ice Path B1F - boulder into the 4,7 hole", game = "gs", done = "EVENT_BOULDER_IN_ICE_PATH_2",
        actions = {{strength = {"IcePathB1F", {{8, 8, "Left"}, {6, 9, "Up"}, {6, 8, "Up"}, {6, 7, "Up"}, {6, 6, "Up"}, {6, 5, "Up"},
            {7, 3, "Left"}, {5, 2, "Down"}, {5, 3, "Down"}, {5, 4, "Down"}, {5, 5, "Down"}, {6, 7, "Left"}}}}}},
    {section = 8, name = "Ice Path B1F - boulder into the 5,12 hole", game = "crystal", done = "EVENT_BOULDER_IN_ICE_PATH_3",
        actions = {{strength = {"IcePathB1F", {{7, 9, "Right"}, {9, 8, "Down"}, {9, 9, "Down"}, {9, 10, "Down"}, {9, 13, "Up"},
            {10, 11, "Left"}, {9, 11, "Left"}, {8, 11, "Left"}, {7, 11, "Left"}, {6, 11, "Left"}, {4, 10, "Down"}, {3, 12, "Right"}}}}}},
    {section = 8, name = "Ice Path B1F - boulder into the 4,7 hole", game = "crystal", done = "EVENT_BOULDER_IN_ICE_PATH_2",
        actions = {{strength = {"IcePathB1F", {{8, 8, "Left"}, {7, 8, "Left"}, {5, 9, "Up"}, {5, 8, "Up"}, {5, 7, "Up"},
            {5, 4, "Down"}, {6, 6, "Left"}, {4, 5, "Down"}}}}}},
    {section = 8, name = "Ice Path B1F - boulder into the 12,13 hole", game = "crystal", done = "EVENT_BOULDER_IN_ICE_PATH_4",
        actions = {{strength = {"IcePathB1F", {{16, 7, "Right"}, {18, 6, "Down"}, {18, 7, "Down"}, {18, 8, "Down"}, {18, 9, "Down"},
            {18, 10, "Down"}, {19, 12, "Left"}, {18, 12, "Left"}, {17, 12, "Left"}, {15, 11, "Down"}, {16, 13, "Left"},
            {15, 13, "Left"}, {14, 13, "Left"}}}}}},
    {section = 8, name = "Ice Path B1F - boulder into the 11,2 hole", game = "crystal", done = "EVENT_BOULDER_IN_ICE_PATH_1",
        actions = {{strength = {"IcePathB1F", {{11, 8, "Up"}, {11, 7, "Up"}, {12, 5, "Left"}, {10, 6, "Up"}, {10, 5, "Up"},
            {9, 3, "Right"}, {10, 3, "Right"}, {12, 4, "Up"}, {13, 2, "Left"}}}}}},
    {section = 8, name = "Ice Path - through to Blackthorn (in front of the Pokemon Center)", done = {flypoint = 25},
        -- (the planner slides on ice now - world.lua "slide"; the scripted
        -- slides here expected a stop the game doesn't make (a ledge onto
        -- ice slides on), 2026-12-06)
        actions = {{go = {"BlackthornCity", 21, 30}}}},

    -- Clair's gym: two 2F boulders into their holes open her room on 1F
    -- (world.lua OPEN_IF); Paul, Fran and Lola stand on the way.
    {section = 8, name = "Blackthorn Gym 1F - Cooltrainer Paul (not Clair)", done = "EVENT_BEAT_COOLTRAINERM_PAUL",
        actions = {{talk = {"BlackthornGym1F", "TrainerCooltrainermPaul"}}}},
    {section = 8, name = "Blackthorn Gym 2F - Cooltrainer Fran (not Clair)", done = "EVENT_BEAT_COOLTRAINERF_FRAN",
        actions = {{talk = {"BlackthornGym2F", "TrainerCooltrainerfFran"}}}},
    {section = 8, name = "Blackthorn Gym 2F - Cooltrainer Cody (not Clair)", done = "EVENT_BEAT_COOLTRAINERM_CODY",
        actions = {{talk = {"BlackthornGym2F", "TrainerCooltrainermCody"}}}},
    {section = 8, name = "Blackthorn Gym 2F - boulder into the 8,7 hole", done = "EVENT_BOULDER_IN_BLACKTHORN_GYM_3",
        actions = {{strength = {"BlackthornGym2F", {{8, 13, "Down"}, {8, 14, "Down"}, {8, 15, "Down"},
            {6, 17, "Up"}, {6, 16, "Up"}, {6, 15, "Up"}, {6, 14, "Up"}, {6, 13, "Up"}, {6, 12, "Up"}, {6, 11, "Up"}, {6, 10, "Up"}, {6, 9, "Up"},
            {5, 7, "Right"}, {6, 7, "Right"}}}}}},
    {section = 8, name = "Blackthorn Gym 2F - boulder into the 8,3 hole", done = "EVENT_BOULDER_IN_BLACKTHORN_GYM_1",
        actions = {{strength = {"BlackthornGym2F", {{5, 1, "Right"}, {6, 1, "Right"}, {7, 1, "Right"}, {8, 1, "Down"}}}}}},
    {section = 8, name = "Blackthorn Gym 1F - Cooltrainer Lola (not Clair)", done = "EVENT_BEAT_COOLTRAINERF_LOLA",
        actions = {{talk = {"BlackthornGym1F", "TrainerCooltrainerfLola"}}}},
    -- Clair (top Lv 40 Kingdra: "next" = Lv 42). Her win gives no badge - the
    -- Dragon's Den test does; those steps run after her (leader steps).
    {section = 8, name = "Blackthorn Gym - Clair", done = "EVENT_BEAT_CLAIR", leader = true,
        actions = {{train = {map = "Route45", level = "next"}}, {heal = true},
            {talk = {"BlackthornGym1F", "BlackthornGymClairScript"}}}},
    {section = 8, name = "Dragon's Den B1F - Cooltrainer Darin", game = "crystal", done = "EVENT_BEAT_COOLTRAINERM_DARIN", leader = true,
        actions = {{talk = {"DragonsDenB1F", "TrainerCooltrainermDarin"}}}},
    {section = 8, name = "Dragon's Den B1F - the Dragon Fang (Clair's Rising Badge, TM24)", game = "gs",
        done = "EVENT_DRAGONS_DEN_B1F_DRAGON_FANG", leader = true,
        actions = {{talk = {"DragonsDenB1F", "DragonsDenB1FDragonFangScript"}}}},
    -- (the shrine's test: five menus answered by story.lua MENU_ANSWERS; the
    -- Rising Badge is wJohtoBadges bit 7)
    {section = 8, name = "Dragon Shrine - the elder's test (the Rising Badge)", game = "crystal", done = {bit = {0xD857, 0x80}}, leader = true,
        actions = {{go = {"DragonShrine", 4, 8}}}},
    {section = 8, name = "Dragon's Den B1F - Clair's TM24 Dragonbreath", game = "crystal", done = "EVENT_GOT_TM24_DRAGONBREATH", leader = true,
        actions = {{scene = {"DragonsDenB1F", 19, 30}}}},
    -- (the Dratini: only once the shrine is loaded again - soft_reset GIFTS.dratini)
    {section = 8, name = "Dragon Shrine - the elder's Dratini", game = "crystal", done = "EVENT_GOT_DRATINI", leader = true,
        actions = {{room = 1}, {gift = "dratini"}}},

    -- ------------------------------------------------ section 9: the League
    -- (the Rising Badge + Dratini to the Hall of Fame - docs/section9_draft.md:
    -- Waterfall, Mt. Mortar's Kiyo (Tyrogue), Route 27 by Surf from New Bark,
    -- Tohjo Falls, Route 26, Victory Road, the Elite Four, Lance.)
    -- Waterfall (HM07, Ice Path 1F): the HM slave can't learn it (Kingler) -
    -- teach_field_tm falls back to the starter (Feraligatr learns HM07), then
    -- anyone. Climbing needs the Rising Badge too (world.lua "climb").
    {section = 9, name = "Teach Waterfall", done = {knows = "WATERFALL"},
        actions = {{teachTm = "WATERFALL"}}},
    -- Elm's Master Ball (ElmsLab.asm: Rising Badge, no question).
    {section = 9, name = "Elm's lab - the Master Ball", done = "EVENT_GOT_MASTER_BALL_FROM_ELM", optional = true,
        actions = {{talk = {"ElmsLab", "ProfElmScript"}}}},
    -- Mt. Mortar: 1F Outside's falls (climb from 22,24) -> 2F -> 1F Inside ->
    -- B1F, Kiyo 16,4. Beaten with room in the party he hands over the
    -- Tyrogue at once (no soft reset); with a full party the gift step
    -- soft-resets for it.
    {section = 9, name = "Mt. Mortar B1F - Karate King Kiyo", done = "EVENT_BEAT_BLACKBELT_KIYO",
        actions = {{talk = {"MountMortarB1F", "MountMortarB1FKiyoScript"}}}},
    {section = 9, name = "Mt. Mortar B1F - Kiyo's Tyrogue", done = "EVENT_GOT_TYROGUE_FROM_KIYO",
        actions = {{room = 1}, {gift = "tyrogue"}}},
    -- Route 27 (by Surf from New Bark's east edge): the first-step scene at
    -- 18,10/19,10 (wRoute27SceneID D985 = 0) is forced and harmless.
    {section = 9, name = "Route 27 - the first step into Kanto", done = {scene = {0xD985, 0}, flag = "EVENT_GOT_DRATINI"},
        actions = {{go = {"Route27", 18, 11}}}},
    -- Tohjo Falls (climb from 11,12), back out east; Megan's sight covers the exit.
    {section = 9, name = "Route 27 - Cooltrainer Megan", done = "EVENT_BEAT_COOLTRAINERF_MEGAN",
        actions = {{talk = {"Route27", "TrainerCooltrainerfMegan"}}}},
    -- Route 26: Joyce and Beth stand on the only way north.
    {section = 9, name = "Route 26 - Cooltrainer Joyce", done = "EVENT_BEAT_COOLTRAINERF_JOYCE",
        actions = {{talk = {"Route26", "TrainerCooltrainerfJoyce"}}}},
    {section = 9, name = "Route 26 - Cooltrainer Beth", done = "EVENT_BEAT_COOLTRAINERF_BETH",
        actions = {{talk = {"Route26", "TrainerCooltrainerfBeth1"}}}},
    -- Victory Road Gate: the badge check at 10,11 (D97A = 0), forced, passes with 8.
    {section = 9, name = "Victory Road Gate - the badge check", done = {scene = {0xD97A, 0}, flag = "EVENT_GOT_DRATINI"},
        actions = {{go = {"VictoryRoadGate", 10, 10}}}},
    -- Victory Road: the rival at 12,8/13,8 (D9B7 = 0), on every way north.
    {section = 9, name = "Victory Road - the rival", done = {scene = {0xD9B7, 0}, flag = "EVENT_GOT_DRATINI"},
        actions = {{scene = {"VictoryRoad", 13, 8}}}},
    -- Route 23 sets the Indigo fly point (SPAWN_INDIGO 13).
    {section = 9, name = "Victory Road to the Indigo Plateau", done = {flypoint = 13},
        actions = {{go = {"Route23", 9, 6}}}},
    -- THE ELITE FOUR (one step: every Indigo Center visit clears the
    -- members' flags - only EVENT_BEAT_ELITE_FOUR stays). Train to Lance's
    -- 50 + 2 first: no Center between the rooms. The heal (the Center) also
    -- resets the chain. Each room: the door, the forced walk up, the member
    -- at 5,7; the exit 4,2/5,2 opens after the win (world.lua OPEN_IF +
    -- WARP_FORCE). Lance: a scene at 4,5/5,5, then the Hall of Fame and the
    -- credits. (Not built: item heals between rooms, the Indigo shop.)
    {section = 9, name = "The Elite Four and Lance", done = "EVENT_BEAT_ELITE_FOUR", leader = true,
        -- (skipIn / skipIf: a restart inside the chain - the rooms wall you
        -- in - goes on from the room it's in, 2026-12-06)
        actions = {{train = {map = "VictoryRoad", level = 52}, skipIn = E4_ROOMS}, {heal = true, skipIn = E4_ROOMS},
            -- (the Indigo clerk: Full Restores, Revives, Full Heals for the
            -- rooms - healed from the Pack between them, {itemHeal})
            {shop = {"IndigoPlateau", {{"FULL_RESTORE", 6}, {"REVIVE", 6}, {"FULL_HEAL", 3}}}, skipIn = E4_ROOMS},
            {talk = {"WillsRoom", "WillScript_Battle"}, skipIf = "EVENT_BEAT_ELITE_4_WILL"}, {itemHeal = true},
            {talk = {"KogasRoom", "KogaScript_Battle"}, skipIf = "EVENT_BEAT_ELITE_4_KOGA"}, {itemHeal = true},
            {talk = {"BrunosRoom", "BrunoScript_Battle"}, skipIf = "EVENT_BEAT_ELITE_4_BRUNO"}, {itemHeal = true},
            {talk = {"KarensRoom", "KarenScript_Battle"}, skipIf = "EVENT_BEAT_ELITE_4_KAREN"}, {itemHeal = true},
            {scene = {"LancesRoom", 5, 5, "EVENT_BEAT_CHAMPION_LANCE"}},
            {credits = true}}},

    -- ------------------------------------------------ Kanto (sections 10-18)
    -- (docs/kanto_draft.md, 2026-12-07. The bot has no Fly: it walks and
    -- surfs. Victory Road Gate's Route 22 side is blocked by a Black Belt
    -- till Snorlax is fought, so Kanto starts with the S.S. Aqua.)
    -- Elm's S.S. Ticket (ElmsLab.asm ElmGiveTicketScript: the Elite Four
    -- beaten, no question).
    {section = 10, name = "Elm's lab - the S.S. Ticket", done = "EVENT_GOT_SS_TICKET_FROM_ELM",
        actions = {{talk = {"ElmsLab", "ProfElmScript"}}}},
    -- The first trip (OlivinePort.asm: any weekday the first time). The
    -- gangway scene at 7,15 asks "Will you be boarding today?" - YES
    -- (story.lua ANSWERS, first trip only); the script walks us aboard.
    -- On board the worried grandpa runs into us (1F 24,6/25,6, on the way);
    -- the ship only docks once his granddaughter is found - the twin in the
    -- captain's cabin (2,25) - only reached through B1F, where a sailor on
    -- duty (30,6/31,6) steps in front of us (the 30,7/31,7 scene) until his
    -- lazy mate in the north cabins is beaten (FastShipB1F.asm: talking to
    -- him first makes Sailor Stanly appear; FastShipCabins_NNW_NNE_NE.asm
    -- turns the scene off). Then the sailor at the gangway (25,2) lets us
    -- off at Vermilion's port (VermilionPort.asm sets FIRST_TIME).
    {section = 10, name = "The S.S. Aqua to Vermilion", done = {flypoint = 7},
        actions = {{scene = {"OlivinePort", 7, 15}, skipIf = "EVENT_FAST_SHIP_FIRST_TIME", skipIn = SHIP},
            {read = {"FastShipB1F", 31, 7, "Up"}, skipIf = "EVENT_FAST_SHIP_INFORMED_ABOUT_LAZY_SAILOR"},
            {talk = {"FastShipCabins_NNW_NNE_NE", "FastShipLazySailorScript"}, skipIf = "EVENT_FAST_SHIP_LAZY_SAILOR"},
            {talk = {"FastShipCabins_SE_SSE_CaptainsCabin", "SSAquaGranddaughterBefore"}, skipIf = "EVENT_FAST_SHIP_FOUND_GIRL"},
            {talk = {"FastShip1F", "FastShip1FSailor1Script"}, skipIf = "EVENT_FAST_SHIP_FIRST_TIME"},
            {go = {"VermilionCity", 10, 6}}}},
    -- Lt. Surge (top Lv 46: "next" = 48).
    {section = 10, name = "Vermilion Gym - Lt. Surge", done = "EVENT_BEAT_LTSURGE", leader = true,
        actions = {{train = {map = "Route11", level = "next"}}, {heal = true},
            {talk = {"VermilionGym", "VermilionGymSurgeScript"}}}},

    -- Sabrina (Saffron - Route 6's gate from Vermilion; her gym's warp pads
    -- are warps to the planner).
    {section = 11, name = "Saffron Gym - Sabrina", done = "EVENT_BEAT_SABRINA", leader = true,
        actions = {{train = {map = "Route8", level = "next"}}, {heal = true},
            {talk = {"SaffronGym", "SaffronGymSabrinaScript"}}}},

    -- Erika (Celadon - Route 7 from Saffron).
    {section = 12, name = "Celadon Gym - Erika", done = "EVENT_BEAT_ERIKA", leader = true,
        actions = {{train = {map = "Route16", level = "next"}}, {heal = true},
            {talk = {"CeladonGym", "CeladonGymErikaScript"}}}},

    -- Misty and the Power Plant (PowerPlant.asm, CeruleanGym.asm,
    -- Route25.asm): the manager (Route 10's plant) sends a grunt into
    -- Cerulean's gym - walking in, he bumps into us and runs (the gym's
    -- scene); then Misty's date on Route 25 (42,6/42,7) sends her home; the
    -- part is hidden in her gym (3,8); back to the manager with it
    -- (EVENT_RETURNED_MACHINE_PART: Kanto has power - the Expansion Card).
    {section = 13, name = "Power Plant - the manager", done = "EVENT_MET_MANAGER_AT_POWER_PLANT",
        actions = {{talk = {"PowerPlant", "PowerPlantManager"}}}},
    {section = 13, name = "Cerulean Gym - the grunt runs off", done = "EVENT_MET_ROCKET_GRUNT_AT_CERULEAN_GYM",
        actions = {{go = {"CeruleanGym", 4, 13}}}},
    {section = 13, name = "Route 25 - Misty's date", done = {clear = "EVENT_TRAINERS_IN_CERULEAN_GYM", after = "EVENT_MET_ROCKET_GRUNT_AT_CERULEAN_GYM"},
        actions = {{scene = {"Route25", 42, 7}}}},
    {section = 13, name = "Cerulean Gym - the Machine Part", done = "EVENT_FOUND_MACHINE_PART_IN_CERULEAN_GYM",
        actions = {{read = {"CeruleanGym", 3, 9, "Up"}}}},
    {section = 13, name = "Power Plant - the Machine Part back (TM07 Zap Cannon)", done = "EVENT_RETURNED_MACHINE_PART",
        actions = {{talk = {"PowerPlant", "PowerPlantManager"}}}},
    {section = 13, name = "Cerulean Gym - Misty", done = "EVENT_BEAT_MISTY", leader = true,
        actions = {{train = {map = "Route25", level = "next"}}, {heal = true},
            {talk = {"CeruleanGym", "CeruleanGymMistyScript"}}}},

    -- Lavender's radio tower: the Expansion Card with power back
    -- (LavRadioTower1F.asm: the gentleman - ENGINE_EXPN_CARD is
    -- wPokegearFlags (D957) bit 3).
    {section = 14, name = "Lavender Radio Tower - the Expansion Card", done = {bit = {0xD957, 0x08}},
        actions = {{talk = {"LavRadioTower1F", "LavRadioTower1FGentlemanScript"}}}},
    -- The Super Rod (Route 12's house: "So? I know I'm right." YES).
    {section = 14, name = "Route 12 - the Super Rod", done = "EVENT_GOT_SUPER_ROD",
        actions = {{talk = {"Route12SuperRodHouse", "Route12SuperRodHouseFishingGuruScript"}}}},
    -- Snorlax (Vermilion, by Diglett's Cave): the Poke Flute station next to
    -- it, A - soft-reset for a shiny (soft_reset STATICS.snorlax tunes the
    -- radio each try). Fought, it opens Diglett's Cave and Victory Road
    -- Gate's way to Route 22 (Kanto and Johto joined on foot).
    {section = 14, name = "Vermilion - Snorlax", done = "EVENT_FOUGHT_SNORLAX",
        actions = {{room = 1}, {static = "snorlax"}}},
    {section = 14, name = "Fuchsia Gym - Janine", done = "EVENT_BEAT_JANINE", leader = true,
        actions = {{train = {map = "Route15", level = "next"}}, {heal = true},
            {talk = {"FuchsiaGym", "FuchsiaGymJanineScript"}}}},

    -- Pewter's old man: the Silver Wing (Lugia, section 17).
    {section = 15, name = "Pewter - the Silver Wing", done = "EVENT_GOT_SILVER_WING",
        actions = {{talk = {"PewterCity", "PewterCityGrampsScript"}}}},
    {section = 15, name = "Pewter Gym - Brock", done = "EVENT_BEAT_BROCK", leader = true,
        actions = {{train = {map = "Route3", level = "next"}}, {heal = true},
            {talk = {"PewterGym", "PewterGymBrockScript"}}}},

    -- Blue waits on Cinnabar: talked to, he goes back to his gym
    -- (CinnabarIsland.asm clears EVENT_VIRIDIAN_GYM_BLUE).
    {section = 16, name = "Cinnabar - Blue", done = "EVENT_BLUE_IN_CINNABAR",
        actions = {{talk = {"CinnabarIsland", "CinnabarIslandBlue"}}}},
    -- Blaine's gym is in the Seafoam Islands (Route 20's cave, 38,7).
    {section = 16, name = "Seafoam Gym - Blaine", done = "EVENT_BEAT_BLAINE", leader = true,
        actions = {{train = {map = "Route21", level = "next"}}, {heal = true},
            {talk = {"SeafoamGym", "SeafoamGymBlaineScript"}}}},

    -- Lugia: back to Johto on foot (Route 22, Victory Road Gate, Routes 26
    -- and 27) and down the Whirl Islands - soft-reset for a shiny.
    {section = 17, name = "Whirl Islands - Lugia", done = "EVENT_FOUGHT_LUGIA",
        actions = {{room = 1}, {static = "lugia"}}},
    {section = 17, name = "Viridian Gym - Blue", done = "EVENT_BEAT_BLUE", leader = true,
        actions = {{train = {map = "VictoryRoad", level = "next"}}, {heal = true},
            {talk = {"ViridianGym", "ViridianGymBlueScript"}}}},

    -- Oak opens Mt. Silver at 16 badges (OaksLab.asm Oak); the Victory
    -- Road Gate's other Black Belt steps aside (Route 28).
    {section = 18, name = "Oak's lab - Mt. Silver opens", done = "EVENT_OPENED_MT_SILVER",
        actions = {{talk = {"OaksLab", "Oak"}}}},
    -- RED (Lv 73-81: "next" = 83 - the longest training of the run, in the
    -- Silver Cave). His script ends in the credits; story.lua's {red}
    -- keeps the record (nothing in the game does).
    {section = 18, name = "Mt. Silver - Red", done = {redBeaten = true}, leader = true,
        actions = {{train = {map = "SilverCaveRoom2", level = "next"}}, {heal = true}, {red = true}}},
}
