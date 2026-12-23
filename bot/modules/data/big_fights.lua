-- big_fights.lua (lives in modules/data/)
-- The big fights of the story in the order they come, for the training
-- rule: the team's fighters train to the top level
-- of the NEXT one not beaten yet, +2 (data/story.lua, a train step with
-- level = "next").
--
-- trainer: "CLASS:NAME" in battle_data.lua's trainers (the highest level in
-- that party, from the game's data/trainers/parties.asm).
-- beaten: the event flag the game sets when it's won.
--
-- Rivals aren't here: the game sets their flags at the start of a new game
-- (to hide him), so they don't say "beaten" - and each rival fight comes
-- before a gym leader at least as strong (16/Bugsy 16, 22 then Morty 25,
-- 32 then Clair 40), so the target only ever ends up the same or higher.

return {
    {name = "Elder Li (Sprout Tower)", trainer = "SAGE:LI", beaten = "EVENT_BEAT_SAGE_LI"},
    {name = "Falkner", trainer = "FALKNER:FALKNER1", beaten = "EVENT_BEAT_FALKNER"},
    {name = "Bugsy", trainer = "BUGSY:BUGSY1", beaten = "EVENT_BEAT_BUGSY"},
    {name = "Whitney", trainer = "WHITNEY:WHITNEY1", beaten = "EVENT_BEAT_WHITNEY"},
    {name = "Morty", trainer = "MORTY:MORTY1", beaten = "EVENT_BEAT_MORTY"},
    {name = "Chuck", trainer = "CHUCK:CHUCK1", beaten = "EVENT_BEAT_CHUCK"},
    {name = "Jasmine", trainer = "JASMINE:JASMINE1", beaten = "EVENT_BEAT_JASMINE"},
    {name = "Pryce", trainer = "PRYCE:PRYCE1", beaten = "EVENT_BEAT_PRYCE"},
    {name = "Clair", trainer = "CLAIR:CLAIR1", beaten = "EVENT_BEAT_CLAIR"},
    -- (passed: beaten for good once that's set too - every Indigo Center
    -- visit clears the members' own flags, 2026-12-07)
    {name = "Will", trainer = "WILL:WILL1", beaten = "EVENT_BEAT_ELITE_4_WILL", passed = "EVENT_BEAT_ELITE_FOUR"},
    {name = "Koga", trainer = "KOGA:KOGA1", beaten = "EVENT_BEAT_ELITE_4_KOGA", passed = "EVENT_BEAT_ELITE_FOUR"},
    {name = "Bruno", trainer = "BRUNO:BRUNO1", beaten = "EVENT_BEAT_ELITE_4_BRUNO", passed = "EVENT_BEAT_ELITE_FOUR"},
    {name = "Karen", trainer = "KAREN:KAREN1", beaten = "EVENT_BEAT_ELITE_4_KAREN", passed = "EVENT_BEAT_ELITE_FOUR"},
    {name = "Lance", trainer = "CHAMPION:LANCE", beaten = "EVENT_BEAT_CHAMPION_LANCE", passed = "EVENT_BEAT_ELITE_FOUR"},
    -- Kanto, in the order the run meets them (data/sections.lua 10-18)
    {name = "Lt. Surge", trainer = "LT_SURGE:LT_SURGE1", beaten = "EVENT_BEAT_LTSURGE"},
    {name = "Sabrina", trainer = "SABRINA:SABRINA1", beaten = "EVENT_BEAT_SABRINA"},
    {name = "Erika", trainer = "ERIKA:ERIKA1", beaten = "EVENT_BEAT_ERIKA"},
    {name = "Misty", trainer = "MISTY:MISTY1", beaten = "EVENT_BEAT_MISTY"},
    {name = "Janine", trainer = "JANINE:JANINE1", beaten = "EVENT_BEAT_JANINE"},
    {name = "Brock", trainer = "BROCK:BROCK1", beaten = "EVENT_BEAT_BROCK"},
    {name = "Blaine", trainer = "BLAINE:BLAINE1", beaten = "EVENT_BEAT_BLAINE"},
    {name = "Blue", trainer = "BLUE:BLUE1", beaten = "EVENT_BEAT_BLUE"},
    -- (Red: no flag of his own - EVENT_RED_IN_MT_SILVER is his object's,
    -- set as he leaves, lost with the credits' reset; the last fight anyway)
    {name = "Red", trainer = "RED:RED1", beaten = "EVENT_RED_IN_MT_SILVER"},
}
