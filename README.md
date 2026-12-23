<p align="center">
  <img src="images/banner.png" alt="autocrystal - 24/7 Shiny Hunting - Pokémon Crystal, live" width="480">
</p>

<p align="center">
  <b>The open-source bot behind the 24/7 Shiny Hunting stream, playing Pokémon Crystal</b><br>
  Nobody is playing: the bot makes every decision itself, from the story to the team to where it hunts.<br>
  Built on <a href="https://github.com/w0pgsc/autocrystal-Shiny-Hunting-Toolkit">autocrystal</a>, the shiny hunting user bot you can run yourself.
</p>

<p align="center">
  <a href="https://github.com/w0pgsc/autocrystal-Shiny-Hunting-Toolkit"><b>autocrystal user bot</b></a> ·
  <a href="HOW-IT-WORKS.md"><b>How it works, in detail</b></a> ·
  <a href="FAQ.md"><b>FAQ</b></a> ·
  <a href="https://discord.gg/xmR8YGtyCh"><b>Discord</b></a>
</p>

## Table of Contents

- [Nobody's Playing: the Bot Decides](#nobodys-playing-the-bot-decides)
- [The Challenge](#the-challenge)
- [The Ground Rules](#the-ground-rules)
- [How a Section Works](#how-a-section-works)
- [The Sections and How Long They Take](#the-sections-and-how-long-they-take)
- [Picking Targets: Where and When to Hunt](#picking-targets-where-and-when-to-hunt)
- [The Team](#the-team)
- [Catching a Shiny](#catching-a-shiny)
- [Battles](#battles)
- [Evolutions](#evolutions)
- [Money and Shopping](#money-and-shopping)
- [Healing](#healing)
- [Getting Around](#getting-around)
- [The PC](#the-pc)
- [Rare Moments](#rare-moments)
- [The Stream and Discord](#the-stream-and-discord)
- [The Code](#the-code)
- [Status](#status)

## Nobody's Playing: the Bot Decides

There's no one behind the controller and no one steering from the side. Once it's started, the bot runs the whole game on its own and makes every decision itself:

| The bot... | How it decides |
|---|---|
| **plays the story** | walks to each event, talks to people, fights the trainers in its way and picks up what the story needs, found by the game's own event flags |
| **decides where and when to hunt** | works out the best plan for the whole section from every encounter table, then goes where the plan is furthest behind ([Picking Targets](#picking-targets-where-and-when-to-hunt)) |
| **builds its team** | picks the catcher, the trapper, two specialists and the HM slave from what it has caught, scoring every possible team ([The Team](#the-team)) |
| **replaces team members** | swaps in a better shiny when one comes along: walks to a Pokémon Center, uses the PC, trains the newcomer |
| **trains** | decides who needs levels, how many, where, and whether a Pokémon fights alone or switch-trains |
| **catches the shinies** | sleep, Mean Look, ball choice: worked out turn by turn from the game's damage and catch formulas ([Catching a Shiny](#catching-a-shiny)) |
| **fights every battle** | picks moves, switches and runs from bad fights ([Battles](#battles)) |
| **evolves the dex** | decides which copy evolves and which stays, and trains it there ([Evolutions](#evolutions)) |
| **farms its own money** | takes Joey's number, answers his calls, beats him again and again, and saves up; later on, better-paying trainers and Big Mushrooms take over ([Money and Shopping](#money-and-shopping)) |
| **shops and heals** | buys balls and potions when it needs them, and decides when a Pokémon Center is worth the walk ([Healing](#healing)) |
| **runs its PC** | deposits, withdraws and changes boxes ([The PC](#the-pc)) |
| **equips held items** | gives each fighter the held item worth most to its moves: a type booster for its main attacks, Leftovers, Quick Claw ([Held items](HOW-IT-WORKS.md#held-items)) |
| **picks up items** | every TM in the world (lying about, given away, or bought at the department stores), the item balls, hidden items and held-item gifts close to where it walks (the weekday siblings on their day), by the game's own flags ([Items](HOW-IT-WORKS.md#items-lying-about-and-what-people-give)) |

What people decide is the **rules**: this README, written into the bot's code before the run, plus a few settings (like the HP to heal at). During the run nobody picks a route, a team member or a move.

## The Challenge

A **shiny living dex**, section by section, in a real playthrough of Pokémon Crystal.

The game is split into sections, one per gym, plus the Elite Four and, at the very end, Red. In each section the bot catches a shiny of **every Pokémon it can find there** before it moves on: from the common ones at 30% to the 1% ones that take months. Then it evolves what needs evolving, beats the gym leader, plays the story to the next gym, and starts again.

It's a *living* dex: one shiny for every form. Three shiny Zubat means one stays a Zubat, one becomes a Golbat, one a Crobat.

## The Ground Rules

- **Normal speed.** The game runs at 1x, like on a Game Boy. No fast-forward.
- **Vanilla.** An unmodified English Pokémon Crystal ROM. The bot only presses buttons and reads the game's memory, like a player looking at the screen.
- **No resets for wild Pokémon.** A shiny that faints or runs away is gone. No retries, no rollbacks, no save scumming.
- **Soft resets in two places only.** The starter, Sudowoodo, gifts, Game Corner prizes and the like come once per game or are handed over by someone, so the bot resets for them the way players do ([FAQ](FAQ.md#what-about-pokémon-you-only-meet-once)). And it resets rounds of the [Bug-Catching Contest](#the-bug-catching-contest) that end without a shiny. Both are a real save in the game and the game's own reset.
- **No breeding.** Every shiny is a wild one (or a one-time Pokémon). Breeding would make eggs shiny 1 in 64; see the [FAQ](FAQ.md#why-no-breeding) for what that leaves out of reach.
- **Savestates only for crashes.** If the PC or emulator crashes, the stream carries on from the last automatic save. Never to undo something that happened in the game.
- **Real time.** The game clock follows the real clock, so morning, day and night on stream are morning, day and night in Central European Time.

## How a Section Works

Each section ends at a gym. Inside a section the bot loops, deciding each step itself:

1. **Story** up to the next gym: it plays the events, trainers and items on the way.
2. **Hunt** until every shiny the section offers is caught: it plans where to go, builds and retrains its team, and farms money as it needs it.
3. **Evolve** whatever has to be evolved for the living dex: it picks the copies and trains them.
4. **Beat the gym leader**, then on to the next section.

The first section is everything before Falkner's gym: Routes 29 to 31, Route 36 up to Sudowoodo, the south of Route 46, Sprout Tower, Dark Cave's first room and the Ruins of Alph's inner chamber. That's 45 shinies, from Rattata to a 1% Dunsparce. The very first one comes before all that: the starter, soft-reset until it's shiny.

The gym's trainers are beaten during the story. The leader waits until the section's hunt and evolving are done, because his win also marks his trainers as beaten. A loss means 2 more levels of training, then the fight again. ([The gym leader, and the rival](HOW-IT-WORKS.md#the-gym-leader-and-the-rival))

**Trade evolutions are left out** (Gengar, Golem, Machamp, Alakazam, Politoed, Steelix, ...): the bot plays alone, there's nobody to trade with.

## The Sections and How Long They Take

Each section only needs what the ones before it didn't give: a Pidgey line finished before Falkner isn't hunted again. Every way the game offers to meet a wild Pokémon counts, from the section that unlocks it: the **Old Rod** and **Headbutt** after Falkner, **Rock Smash** after Sudowoodo, **Surf** and the **Good Rod** after Morty, the **Super Rod** in Kanto, and the swarm callers once their numbers are in the phone. A new method also opens up the places from earlier sections.

| # | Section | New places and methods | Wild shinies to catch | Rarest ones | Days on average | Lucky / unlucky (1 in 10 runs) |
|---|---|---|---|---|---|---|
| 1 | Before Falkner | Routes 29-31, Route 36, south of Route 46, Sprout Tower, Dark Cave's first room, Ruins of Alph's inner chamber | 45 | Dunsparce 1%, Teddiursa and Phanpy 5% (morning), Hoppip 5%, Weedle 5% | **915** | 537 / 1,343 |
| 2 | Before Bugsy | Routes 32-33, Union Cave, Slowpoke Well, Ilex Forest; **Old Rod**, **Headbutt**; Ralph's Qwilfish swarm | 34 | Paras 5%, Psyduck 10%, Onix 10%, Qwilfish 15% (swarm), Aipom and Exeggcute 20% (rare trees) | **414** | 284 / 535 |
| 3 | Before Whitney | Routes 34-35, National Park; Arnie's Yanma swarm; the **Bug-Catching Contest**; Game Corner prizes | 16 + Scyther and Pinsir | Yanma 1% (30% in a swarm), Ditto 5%, Jigglypuff 5%; Scyther and Pinsir 5% (Contest only) | **280**, plus the Contest's hours | 110 / 523 |
| 4 | Before Morty | Route 37, Burned Tower; **Rock Smash** | 4 | Shuckle 10% (rocks), Stantler 40%, two Koffing (one becomes the Weezing) | **34** | 12 / 57 |
| 5 | Before Chuck | Routes 38-41, Olivine, Cianwood, outside the Ruins of Alph, Union Cave's lowest floor, Dark Cave's Blackthorn side; **Surf** and the **Good Rod** | 17 | Tauros 5%, Miltank 5%, Mantine 10% (surfing), Staryu, Corsola, Shellder 10% (Good Rod), Smeargle 10% | **298** | 179 / 439 |
| 6 | Before Jasmine | nothing new to catch | 0 | – | – | – |
| 7 | Before Pryce | Route 42, Mt. Mortar, Route 43, Lake of Rage | 5 | Farfetch'd 20%, Machop 20%, Marill 30% (surfing) | **63** | 29 / 108 |
| 8 | Before Clair | Route 44, Ice Path, Route 45, Whirl Islands | 16 | Skarmory 5%, Jynx 10%, Sneasel 10%, Dratini 10% (Good Rod) | **253** | 151 / 381 |
| 9 | Before the Elite Four | upper Mt. Mortar, Routes 26-27, Tohjo Falls, Victory Road | 6 | Ponyta 20%, Rhyhorn 30%, Doduo 40% | **68** | 34 / 111 |
| | **Johto** | | **143** | | **2,325** | |
| 10 | Before Lt. Surge | nothing new to catch | 0 | – | – | – |
| 11 | Before Sabrina | Routes 5, 7 and 8 | 3 | Houndour 20%, Murkrow 30% | **55** | 17 / 99 |
| 12 | Before Erika | Celadon, Route 16; the Porygon prize | 4 | Slugma 5% | **261** | 73 / 519 |
| 13 | Before Misty | Cerulean, Routes 4, 9, 24, 25 and the north of Route 10 | 5 | Clefairy 5%, Electabuzz 5%, Voltorb 30% | **214** | 72 / 438 |
| 14 | Before Janine | Rock Tunnel, Routes 12-15 and 18, Fuchsia, Diglett's Cave; **Super Rod** | 5 | Chansey 1% (two of them), Kangaskhan 5% | **492** | 165 / 855 |
| 15 | Before Brock | Routes 1-3 and 22, Mt. Moon, Viridian, Pallet Town | 2 | Pikachu 5% | **148** | 34 / 280 |
| 16 | Before Blaine | Routes 19-21, Cinnabar | 1 | Mr. Mime 10% | **40** | 3 / 88 |
| 17 | Before Blue | Lugia, a one-time Pokémon | 0 | – | – | – |
| 18 | Before Red | Route 28, Mt. Silver | 5 | Larvitar 9%, Magmar 10%, Misdreavus 30% | **156** | 70 / 272 |
| | **Kanto and Mt. Silver** | | **25** | | **1,366** | |
| | **The whole hunt** | | **168** | | **3,691** | |

*Days on average* is non-stop hunting for that section's wild Pokémon, from the simulation below. *Lucky / unlucky* is how fast the luckiest tenth and how slow the unluckiest tenth of the runs are. A percentage is the best chance to meet that Pokémon in one encounter anywhere in the section.

**The whole challenge: about 3,843 days,** ten and a half years. That's the hunt above plus everything else the bot has to do:

| | Days |
|---|---|
| The hunt for wild Pokémon | 3,691 |
| The Bug-Catching Contest: the hours it takes from the hunt | 72 |
| Soft resets for 15 one-time Pokémon | 71 |
| Evolutions, team training, the story and the gyms | 9 |
| **Everything** | **3,843** |

The first section alone, with the shiny starter, its evolutions and its story, is about **923 days**. `!eta` in the YouTube chat works with the same calculation and does it again after every catch.

### The Bug-Catching Contest

Scyther and Pinsir live **only** in the Bug-Catching Contest in National Park, at 5% each. Played once a day, the way the game intends, it would be the slowest part of the whole challenge by far: about 8,900 contest encounters a year, so **about 18 years** for one shiny Scyther.

So the bot doesn't play it once a day. The game only marks the day's contest as done when its results end, and it can't be saved during a round. The bot saves at the officer, plays a round, and when the round ends with nothing caught it soft resets, which opens the contest again. That's a real in-game save and the game's own reset, the same rule as for the one-time Pokémon, never a savestate. It does this for **6 hours on every contest day**, then goes back to the hunt.

| | |
|---|---|
| When | Tuesdays, Thursdays and Saturdays, 6 hours of rounds |
| A round | 20 minutes, plus about 2 for the talk and the reset: **about 15 rounds** a contest day |
| Encounters | about **57 a round**: in the contest, 40% of steps in the extra-tall grass meet something (20% elsewhere), so nearly all of it is battles at ~21 seconds each |
| A year | about **133,000** contest encounters |
| One shiny Scyther (or Pinsir) | 8,192 ÷ 0.05 = 163,840 encounters: **about 1.2 years** on average |
| Both | **about 1.5 years** (half of all runs), **1.8** on average; 6 months for the luckiest tenth, 3.6 years for the unluckiest |

A round with a catch is played to its end and saved at once. Scyther and Pinsir never hold up a gym: the contest starts in the Whitney section, and its days carry on in the later sections until both are caught. Its hours come out of the hunt, about a tenth of the week, which adds roughly 2 months to the run. The contest numbers here are estimates from this arithmetic, not from the simulation, and a round's real length hasn't been measured in the game yet.

### One-time Pokémon

Some Pokémon come only once per game. The bot soft-resets for these until they're shiny:

- **In Johto:** the starter, the Togepi egg, the Odd Egg, Abra, Cubone and Wobbuffet from Goldenrod's Game Corner, Sudowoodo, Eevee, an Electrode in the Rocket hideout, Dratini and Tyrogue.
- **In Kanto:** Porygon from Celadon's Game Corner, Snorlax and Lugia.

A reset took 50 seconds on average for the starter (measured over 1,607 of them), so one at 1 in 8,192 is about 4.7 days at normal speed. Abra and Cubone are needed twice, which makes 15 in all: about 71 days together. The Odd Egg is shiny 1 time in 7. The red Gyarados is always shiny.

**Not built yet:** Raikou, Entei, Suicune, Ho-Oh and the Friday Lapras.

**Raikou and Entei will take much longer.** They roam, and the game rolls each one's DVs **the first time you meet it**, then keeps them for good (`LoadEnemyMon`: once its HP is saved after that first battle, nothing is rolled again). So it's one roll per beast per reset, and every reset needs a new chase:

- **Picking Continue sends both to a random route** of the 16 they roam (`JumpRoamMons`), and **every map change moves them** to a neighbouring route (`UpdateRoamMons`).
- **On the same route, a wild encounter is the beast about 10% of the time** (100/256, then 1 in 4 for that beast).
- The bot can read where each one is from the game's memory and cross map borders until one lands on its route: about a minute. Then around 10 encounters at ~23 seconds: **roughly 5 minutes per beast, about 10½ for both** in one attempt.

On average that's about 4,100 attempts until the first of the two is shiny (both are checked each time), then about 8,200 more for the other alone: **about 2 months for the pair**, where the 4.7 days a Pokémon above would have said 9.

Catching a shiny one is its own fight: they **always run away** unless trapped, so the trapper has to be faster. A shiny always has Speed DV 10, so a shiny Raikou has exactly 105 Speed at Lv 40: a Haunter needs Lv 46 to 53 for that, depending on its own Speed DV (Entei: 40 to 47). And their **catch rate is 3**, about 5% per Ultra Ball even asleep, so around 20 balls.

### Where the numbers come from

**The hunt:** the bot's own planner, played out up to 400 times per section with the game's wild tables (grass, caves, water, rods, headbutt trees, rocks), 1 in 8,192 shinies and normal speed, with a new plan after every catch, like on the stream. The speeds:

| | Seconds per encounter | Source |
|---|---|---|
| Grass | ~23 | measured on the bot: 145-160 an hour |
| Dark Cave | ~27 | measured: 128 an hour |
| Sprout Tower | ~42 | measured: 85 an hour |
| Surfing | 25-34 | the water's encounter rate, like grass |
| Fishing | ~31 | estimate: two casts per bite, then the battle |
| Headbutt | 28-33 | estimate: rare trees 80%, good trees 50% |
| Rock Smash | ~50 | estimate: 40% per rock, rocks come back on a map change |

Every tree map is assumed to have a rare tree for the bot's Trainer ID. Yanma is in there at its normal 1%, without its swarm. Qwilfish, which the Old Rod only finds in a swarm, is in with the 19 days of fishing it takes, but not the wait for the swarm.

**The rest of the day is in the speeds.** Joey, Pokémon Centers, shopping, catches, walks and restarts all cost time. Over four whole days on the stream, the bot still met 5% more Pokémon than the speeds above allow, so nothing is added for them.

**Resets, training and story:** 50 seconds a reset, as measured for the starter. The training comes from the EXP every evolution needs, adjusted to how long the first section's took in a test run. The story's hours come from the first section on the stream and two test runs of the game.

**What it leaves out,** and what makes the real run longer:

- **Lost shinies:** the simulation catches every one. In the real game a shiny can flee or faint, and then that Pokémon is hunted again.
- **Long downtime,** like a server outage.
- **What isn't built yet:** the stone evolutions, Raikou, Entei, Suicune, Ho-Oh and the Friday Lapras.

The fishing, Headbutt and Rock Smash speeds are estimates until the stream gets there.

## Picking Targets: Where and When to Hunt

*The maths and an example: [the planner](HOW-IT-WORKS.md#1-where-to-hunt-the-planner) and [picking a spot](HOW-IT-WORKS.md#2-picking-a-spot).*

Nobody tells the bot where to go: it decides where and when to hunt by itself.

Every Pokémon has its own places and times: Gastly only at night, Teddiursa only in the morning, Dunsparce at 1% in Dark Cave. The bot knows every encounter table of the game, by map and time of day.

- **A plan for the whole section.** The bot works out how many hours of each morning, day and night to spend where, so the section is finished as soon as possible. Every encounter counts, however rare the Pokémon it's still waiting for.
- **Time-only Pokémon first.** If something only shows up at night, the night is spent on it first.
- **Where it's furthest behind.** The bot keeps count of the hours each spot was promised and the hours it got. It goes to the one that's owed the most, so every spot gets its share, the small ones too.
- **Routes before Dark Cave by day.** Dunsparce is in Dark Cave at every time of day, but only at 1%. By day the routes come first, until they have nothing left that's needed.
- **It stays.** The bot moves on when the time of day changes, or when the spot has nothing left to do. It doesn't hop between routes every few minutes. On a route with several meadows it picks one for the whole stay, and another the next time.
- **A new plan after every catch.** The hours always follow what's still missing.
- **Its targets on screen.** The overlay shows the current targets, rarest and map-exclusive ones first. In the YouTube chat, `!target` and `!locationodds` answer with the targets and the plan for this time of day.

This is the plan at the very start, with nothing caught yet:

| Time of day | Where the hours go |
|---|---|
| Morning (4-10 AM) | Dark Cave 50%, Route 46 43%, Route 31 7% |
| Day (10 AM-6 PM) | Route 31 38%, Route 30 27%, Route 36 25%, Route 29 8%, Ruins of Alph 2% |
| Night (6 PM-4 AM) | Route 31 52%, Sprout Tower 25%, Route 30 23% |

## The Team

*Why Butterfree, Gastly and Zubat: [the catching crew](HOW-IT-WORKS.md#3-the-catching-crew-butterfree-gastly-and-zubat); how the team is scored: [picking the team](HOW-IT-WORKS.md#8-picking-the-team).*

<p align="center">
  <img src="images/team.png" alt="The team: starter, catcher, weakener, specialist, HM slave" width="640">
</p>

The bot builds its own team. Nobody picks a team member: the bot decides who fills each job from the Pokémon it has caught, and replaces them when something better comes along. Six slots, each with a job:

- **The starter** (Totodile) fights the story battles and gym leaders, alongside the specialists. It's not guaranteed a place: if three shinies make a clearly better team, it goes to the box.
- **The catcher** puts the shiny to sleep. Always the **Butterfree line**: it learns Sleep Powder at Lv 15, which lands 75% of the time (Hypnosis 60%), and it's trained until it outspeeds everything still wanted in the section. A regular Caterpie does the job until a shiny one takes over. ([Why, in numbers](FAQ.md#why-does-the-bot-catch-with-a-butterfree))
- **Up to two specialists** (three if the starter is benched), shiny catches from the run, picked once Falkner is beaten. They're chosen together with the starter by level, type coverage and rarity, a third each, so a rare shiny beats a common one of the same strength. Roles count too: a physical and a special attacker together score more, so a heavy physical starter like Feraligatr pulls the specialists towards special attackers.
- **The trapper** catches the shinies that can run away (Teddiursa, Phanpy, Unown). It's a **Gastly**, trained to Lv 13 for Mean Look or further until it's faster than every one still needed, and it leads wherever one of those is hunted. A regular Gastly, caught on Route 31 at night, does the job until a shiny one takes over. ([Why, in numbers](HOW-IT-WORKS.md#the-trapper-gastly-for-the-ones-that-run-away))
- **The backup weakener** is a **Zubat**. The bot normally throws balls at a sleeping shiny without attacking it, so the Zubat only comes in when a shiny can't be put to sleep: its Leech Life is the one move before Falkner that hurts every target, Ghost-type Gastly included, without risking a knockout.
- **The headbutter** joins in the second section, for the Headbutt trees: a shiny Slowpoke, which learns Headbutt at Lv 34.
- **The HM slave** carries the field moves (Cut, Surf, Strength, Whirlpool, ...) so nobody else has to. It's the **first shiny Sentret** the bot catches, evolved into a Furret. The only Pokémon that can take its job is a **shiny Krabby**, levelled into a Kingler.

The catcher, the trapper and the Zubat are the only jobs a regular Pokémon may do. Everything else is a shiny the bot caught itself. When a better shiny comes along, the bot gives it the job on its own: it walks to a Pokémon Center, swaps the newcomer in from the PC and trains it.

**Training:** the bot decides who needs levels and trains them itself. Specialists are trained to the next big fight's top level + 2 (Falkner's Pidgeotto is Lv 9, so Lv 11). A trainee fights alone when it wins comfortably, for double EXP, and switches out at the start of a fight otherwise, to share it.

## Catching a Shiny

*Turn by turn, with every limit: [catching a shiny](HOW-IT-WORKS.md#4-catching-a-shiny-turn-by-turn).*

When a shiny appears, the bot catches it by itself, deciding every turn:

1. **Sleep.** The catcher uses its sleep move until the shiny is asleep, as often as it takes.
2. **Throw.** As soon as it sleeps, the balls go at it, at full HP. Attacking first would only save a few balls, takes minutes, and every hit is a risk.
3. **The right ball.** The cheapest one in the bag that does the job nearly as well as the best: a dearer ball is thrown only when it saves at least one throw on average. Never a Master Ball.

If the shiny wakes up, it's put back to sleep. The chance per ball on a sleeping Pokémon at full HP is 38% for a Pidgey with a Poké Ball, 20% for a Teddiursa, 10% for a Scyther ([all of them](FAQ.md#how-likely-is-the-catch)). Only a shiny that can't be put to sleep is attacked, down to about 40% HP and by the game's own damage maths.

**Only shinies still needed are caught.** One the living dex already has every copy of (this section or a later one) is **counted** and logged, and shows up as "3/2" in the overlay's table and on Discord as not needed, but the bot runs from it, so the boxes don't fill up with extras.

**Shinies that can run away** (Teddiursa and Phanpy run half the time, every turn they're awake) get the trapper instead: **Mean Look** first so it can't run, then sleep, then balls, without switching, since switching would let it go. Shinies that can **end the battle with a move** (Roar, Whirlwind, Teleport: Mean Look doesn't stop those) are put to sleep and get the balls straight away, the same way.

## Battles

*Move choice, switching, running and training in detail: [battles](HOW-IT-WORKS.md#5-battles).*

The bot fights every battle itself: story trainers, gym leaders, Joey, wild Pokémon. Every choice uses the real numbers from the game: types, stats, stat changes, moves and damage rolls.

- **Best move:** the one that knocks the opponent out fastest, counting accuracy. Stat moves (Leer, Growl, ...) are used when they save a turn and it's safe.
- **Switching:** to a teammate that clearly does better, after a faint to the best matchup, and when the trainer's next Pokémon is a bad match.
- **Running:** from wild Pokémon that are a bad idea. A super-effective move, one that can poison, paralyse or put to sleep, or nothing of ours that hurts it.
- **New moves** are judged against the four it already has, not by power alone. Every move in the game is rated, and pairs that work together count (Rest + Sleep Talk, Hypnosis + Dream Eater, Defense Curl + Rollout). Useless ones like Leer, Growl and Whirlwind are never learned. HMs and each team member's job moves (sleep, Mean Look, Zubat's weakest hit) are never forgotten. A TM that's a big upgrade is taught straight away: 40%+ for a one-copy TM, 20%+ for one a store sells. The rest are kept for the Elite Four and then shared out to whoever gains most. From the second section on, someone on the team always knows Headbutt for the trees. ([Which moves it keeps](HOW-IT-WORKS.md#which-moves-it-keeps), [TMs](HOW-IT-WORKS.md#tms-who-learns-which))
- **Against trainers** it also uses Rest, then Sleep Talk or Snore while asleep, healing moves before potions, Curse and Belly Drum, and sleep or paralysis on a Pokémon that would otherwise win.
- **Potions in battle** when the active Pokémon is low and no Pokémon Center is near.

## Evolutions

The bot works out which forms the living dex still needs, picks which copy evolves and which stays as it is, and trains it.

- **Level evolutions** (Pidgeot at 36, Jumpluff at 27, ...) are trained up before the section's gym.
- **Rare evolved forms are evolved, not hunted.** The Burned Tower has a 1% Weezing, but Koffing is 59% there, so the bot catches a second shiny Koffing and trains it to Lv 35. This applies whenever the pre-evolution is met at least twice as often in the section. A shiny Weezing that turns up anyway still counts.
- **Friendship evolutions** (Crobat) are walked and fought until happy.
- **Stone evolutions** aren't built yet. They never hold up a section, but **their copy is caught now**, while the species is on the section's routes: the second shiny Growlithe for Arcanine is hunted before Falkner and waits in the box for its Fire Stone.
- The Pokémon that has to **stay unevolved** for the living dex is kept from evolving: the bot presses B during the evolution, like a player would.

## Money and Shopping

The bot farms its own money. It comes from **Youngster Joey**: the bot takes his phone number, and every time he calls for a rematch it goes to fight his Rattata, **$64** a win. Cave maps have no phone signal, so the bot weighs that in when it's waiting for his call.

From the second section on, better money takes over: wild Paras in Ilex Forest hold **Big Mushrooms** ($2,500 each) now and then, and **Fisher Ralph** pays far more for a rematch than Joey, whose number is then deleted ([the details](HOW-IT-WORKS.md#from-the-second-section-big-mushrooms-and-the-phone)).

The other numbers it takes are the **swarm callers'**, while their Pokémon is still needed: Hiker Anthony (Dunsparce), Bug Catcher Arnie (Yanma) and Fisher Ralph (Qwilfish). Their swarms turn a 1% Pokémon into a 30-40% one until midnight; the [FAQ](FAQ.md#what-are-swarms-and-why-does-the-bot-answer-the-phone) has the maths.

- **Poké Balls first.** The bag is topped up to 99 at the nearest Poké Mart, in lots of at least 10, whenever there's the money for it.
- **Then savings.** With a full bag, the rematches carry on until there's a $100,000 cushion.
- **Supplies.** Five potions and three Antidotes are kept, never Energy Powder or Energy Root (they cost friendship).
- **A floor.** $500 always stays for emergencies.

## Healing

The bot decides when a Pokémon needs healing and where.

- **Pokémon Center first.** When the lead is low on HP, has a status, or runs out of PP for its attacks, the bot walks to a Center.
- **Always ready for a shiny.** While hunting, the sleep move is kept at full PP: once it has been used, the bot refills it at a Center within 150 steps before it hunts on. It also doesn't start hunting with anyone under 90% HP.
- **Before the first badge**, it's always the Center: Cherrygrove and Violet are never far.
- **In caves** a strong team fights on: one Pokémon may faint while the others are healthy.
- **Potions and Antidotes** only when no Center is in reach.

## Getting Around

The bot has a map of the whole game, made from the game's own data: every map, every wall, ledge, door, cave and route connection.

- **Routes** are planned like a player would walk them: around trainers it hasn't fought, around tall grass when it's not hunting, and over ledges only in the right direction.
- **Hunting** means walking loops through the grass or cave, not standing still.
- **When it gets stuck**, it notices by itself: after 10 minutes without progress it backs out of whatever it was doing, heals at the nearest Pokémon Center and starts again from there.
- **The story** is played the same way: the bot finds the next event by its flag in the game's memory (the same way the game knows what has happened), walks there and does it.

## The PC

The party has 6 slots, a box has 20. The bot uses **Bill's PC** itself:

- deposits shinies that aren't on the team;
- withdraws the ones it needs, e.g. one set aside to evolve, or a new team member;
- **changes boxes** when one is full. In Gen 2 that saves the game, so the bot answers that prompt only when it's sure it's on its own save.

A shiny is never released: every menu step is checked before pressing A. The only Pokémon it lets go are regular ones it caught for the item they held.

## Rare Moments

Beyond shinies the bot watches for everything rare and calls it out on the stream overlay:

- **Perfect DVs** (15/15/15/15) and **0/0/0/0**: 1 in 65,536 each
- **Almost shiny:** only the Attack DV kept it from being shiny
- **Four of a kind** DVs, like 7/7/7/7: 1 in 4,681
- **DV records:** the highest and lowest of the run
- **Streaks:** the same Pokémon many times in a row, with the odds
- **Droughts:** no shiny for a long time, and how rare that is
- **Milestones:** 10,000 encounters, the 1,000th Zubat, the 5th shiny Pidgey, ...

## The Stream and Discord

- **The stream** runs around the clock on its own server, on YouTube.
- **The overlay** is drawn in the game's own style: Gen 2 text boxes, fonts and sprites. It shows the current encounter, the targets and how they compare to their odds, the team, recent shinies, the shiny dex, and a log of what the bot is doing and why.
- **The YouTube chat** can ask the bot things: `!target`, `!shinies`, `!encounters`, `!next`, `!locationodds`, `!eta`, `!time` and `!clip`. `!commands` lists them. After a catch, `!nickname` suggests a name for the new shiny.
- **Clips:** every needed shiny gets a clip of its encounter and catch.
- **[Discord](https://discord.gg/xmR8YGtyCh):** every shiny, perfect DV and 0/0/0/0 is posted the moment it shows up: sprite, DVs, Hidden Power, how often that species has been met, and whether the catch worked. There's a daily log too, and new autocrystal releases are posted there.

## The Code

The stream bot is open source, and it's in this repository. The copy here is updated now and then, so it can be behind the one on the stream, and a file named in [How it works](HOW-IT-WORKS.md) may not be in it yet.

- **`bot/`** is the bot itself, Lua scripts for BizHawk. `launcher.lua` starts it; `modules/play.lua` plays the game: story, hunting, battles, healing, shopping and the team; `modules/data/` holds the planner, walker, battle logic, team, PC, Mart and the game's data (maps, encounter tables, moves, built from the pokecrystal disassembly by `tools/`). The hunting modules (`wild.lua`, `fishing.lua`, `headbutt.lua`, ...) are the same ones the [autocrystal user bot](https://github.com/w0pgsc/autocrystal-Shiny-Hunting-Toolkit) uses.
- **`bot/chat/`** reads the YouTube chat and hands the commands to the bot. It needs a YouTube API key of your own (`bot/youtube.example.txt`).
- **`bot/overlay/`** is the stream overlay: browser pages, drawn with the game's own tiles and font, fed by a small relay the bot talks to. During a fix or a restart, a **maintenance card** covers the whole stream: the Pokégear's clock card says since when it's paused, and why. It's switched on with the launcher's **Maintenance on** button (the reason goes in the box next to it), with `overlay/maintenance.ps1 -Why "..."`, or by the bot itself when it stops on its own. It stays on through a BizHawk restart and says "Back!" when the bot starts again.
- **`discord-server/`** holds the Python tools that set up the Discord server and post releases, daily logs and the autocrystal README there.

**Running it yourself:** put [BizHawk 2.11.1](https://github.com/TASEmulators/BizHawk/releases) into `BizHawk\` and your own Pokémon Crystal ROM wherever you like, then double-click `start.bat`. Sprites come from the Stats window's **Download sprites...** button, like in the user bot. The overlay needs the game's graphics in `bot/overlay/gfx/`, copied from the [pokecrystal disassembly](https://github.com/pret/pokecrystal); they aren't in this repository.

## Status

The stream is in testing and hasn't launched yet. At launch everything starts from zero: a new game, and the hunt for the shiny starter live from the first minute.

**Built:** the whole game from the first step to Red, all 18 sections: the story, every gym, the Elite Four and Kanto, hunting in grass, caves and water, all three rods, Headbutt, Rock Smash, swarms, the Bug-Catching Contest, Game Corner prizes, soft resets for one-time Pokémon, the team, evolutions by level, friendship and stats, money, the PC, TMs and held items.

**Tested in the game:**
- **The first section** plays on the test stream at normal speed.
- **Crystal from a new game to Whitney's badge** in one long test run, with regular Pokémon caught in place of shinies.
- **The rest of the game, up to beating Red,** in a test run of the same code on Pokémon Gold, with a shortened hunt.

Expect the code to change.

**Not built yet:** stone evolutions, Raikou, Entei, Suicune, Ho-Oh and the Friday Lapras.
