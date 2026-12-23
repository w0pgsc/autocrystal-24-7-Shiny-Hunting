<p align="center">
  <img src="images/banner.png" alt="autocrystal - 24/7 Shiny Hunting" width="480">
</p>

# How the Bot Works, in Detail

The [README](README.md) gives the overview, the [FAQ](FAQ.md) the odds. This page goes through every decision the bot makes, with the numbers behind it. They're all the bot's own: during the run nobody picks a route, a team member, a move or a ball for it. What people wrote beforehand are the rules it decides by. The numbers come from the bot's code (file names in brackets), the game's code (the [pokecrystal disassembly](https://github.com/pret/pokecrystal)), and the bot's logs at normal speed.

- [1. Where to Hunt: the Planner](#1-where-to-hunt-the-planner)
- [2. Picking a Spot](#2-picking-a-spot)
- [3. The Catching Crew: Butterfree, Gastly and Zubat](#3-the-catching-crew-butterfree-gastly-and-zubat)
  - [The trapper: Gastly, for the ones that run away](#the-trapper-gastly-for-the-ones-that-run-away)
- [4. Catching a Shiny, Turn by Turn](#4-catching-a-shiny-turn-by-turn)
- [5. Battles](#5-battles)
- [6. Running From Wild Pokémon](#6-running-from-wild-pokémon)
- [7. Training](#7-training)
- [8. Picking the Team](#8-picking-the-team)
- [9. Healing and Potions](#9-healing-and-potions)
- [10. Money: Joey and the Mart](#10-money-joey-and-the-mart)
- [11. Walking](#11-walking)
- [12. The PC and Evolutions](#12-the-pc-and-evolutions)
- [13. The Odds on the Overlay](#13-the-odds-on-the-overlay)

## 1. Where to Hunt: the Planner

*(`modules/data/hunt_planner.lua`, `goals.lua`)*

### What the bot knows

For every map of the section and every time of day (morning 4-10 AM, day 10 AM-6 PM, night 6 PM-4 AM), the bot has the game's wild table: seven slots at 30/30/20/10/5/4/1%, which Pokémon fills each, and how often a step meets something. From that it knows, for every spot:

- **the share** of encounters each Pokémon makes up there (Gastly is 85% of Sprout Tower at night);
- **the seconds per encounter** at normal speed: 20 seconds for the battle (in, run, out) plus 28 ÷ the encounter rate for the walking. Grass (10%) comes to about 23 seconds, Dark Cave (4%) 27. Sprout Tower is measured at 42 seconds, because the formula said 34 and the logs disagreed.

So every spot makes **shinies per hour** for each Pokémon:

> shinies per hour = 3,600 ÷ seconds per encounter × share ÷ 8,192

A 10% Pokémon on grass: 3,600 ÷ 23 × 0.10 ÷ 8,192 = 0.0019 an hour, one every **22 days** of non-stop hunting.

### What it needs

The goals (`goals.lua`) list every form the section offers and how many shinies that takes. Three shiny Zubat for Zubat, Golbat and Crobat; two Koffing when one becomes the Weezing. Trade evolutions are left out, stone evolutions don't hold up the gym, and an evolved form that a much commoner one turns into is evolved, not hunted (a 1% Weezing comes from a 59% Koffing).

### The plan

The planner hands out each time of day's hours (6 morning, 8 day, 10 night) between the spots open then. The aim: **the slowest Pokémon still needed should be done as soon as possible**, then the next slowest, and so on.

For each Pokémon, its *days* = shinies still needed ÷ shinies a day it gets from the plan. The planner minimises the sum of every Pokémon's days to the **8th power**. The 8th power makes the slowest one count far more than the rest, so it's in effect "make the worst case as fast as it can be", but spare hours still go to whatever is furthest behind. It's solved in 1,500 small steps: each step, for each time of day, the spot that cuts the sum the most gets a little more of that time's hours (the Frank-Wolfe method). Spots left with under 1% of a time of day's hours are dropped.

**One more rule: a time of day's own Pokémon first.** If something still needed only appears at night, the night's hours go to it first; Pokémon met at other times count there only as they come along. The section finishes just as soon either way (the mornings hold it up), but the catches come earlier.

### Fishing, Headbutt and swarms

*(`modules/data/field_hunt.lua`, `world.lua`, `goals.lua`, `hunt.lua`)*

From the second section, the **Old Rod** (Route 32's Pokémon Center) and **Headbutt** trees join the grass. Rock Smash follows in the fourth section, Surf and the Good Rod in the fifth, the Super Rod in Kanto. A new method also reopens earlier sections' water and trees: Poliwag and Krabby on the Old Rod in Violet, on Routes 30-31 and in Cherrygrove; Exeggcute and Pineco in their trees.

- **Separate spots:** a map's grass, its water and each kind of tree are three different spots in the plan.
  - A cast bites half the time (the game's 128/256).
  - Which trees give Pokémon, and how often, depends on the trainer ID: a "rare" tree 80% (its own rare table), a "good" one 50%, a "weak" one 10%.
  - A try is counted as about 5 seconds for a cast and 6 for a Headbutt, until measured.
- **The headbutter:** a shiny **Slowpoke**, which learns Headbutt at **Lv 34**.
  - It's trained to 34 while the hunt goes on, then the evolve phase takes it the last 3 levels: **it becomes the section's Slowbro** (Lv 37). That's 3 more levels instead of a second Slowpoke trained from scratch. Headbutt stays through the evolution; a Slowbro does the job just as well. The next shiny Slowpoke stays a Slowpoke.
  - It only takes a party slot at a tree, or while it trains; Headbutt works from any slot.
  - Once TM02 (Ilex Forest, after Cut) is in the bag, it's taught that instead.
- **Speckle tiles:** outdoors, the game picks a battle's opening from a map tile near the player and the last wild level. The "speckle" opening calls the random generator about 7,500 times, which fixes the wild Pokémon's DVs, so on such a tile a shiny is near impossible. A shiny Heracross from one Azalea tree spot was about 1 in 440,000.
  - Before each cast or Headbutt outdoors, the bot checks the tile the way the game does, and moves to another one if it would get the speckle.
  - Caves and Ilex Forest are never affected.
- **Swarms:** Fisher Ralph's calls start a Qwilfish swarm on Route 32, the only way to an Old Rod Qwilfish. Bug Catcher Arnie's start the Yanma swarm on Route 35, Hiker Anthony's the Dunsparce swarm in Dark Cave.
  - On a swarm day, the bot goes there before anything else, while that Pokémon is still needed and the swarm makes it at least 5 times as common.
  - Qwilfish only counts as needed once Ralph's number is in the phone.
  - The bot reads the swarm from the game's daily flag, and the log says when it turns on and when it ends. Ralph's call itself goes by like any other text box.
  - A swarm fish is easy to tell apart: Route 32's Old Rod gives **Lv 5** fish during the swarm (Magikarp and Qwilfish) and Lv 10 Magikarp and Tentacool otherwise. The first test run met its Qwilfish 14 minutes after taking Ralph's number.
- **The rod on SELECT** is set the way a player does it: Pack, Key Items, the rod, SEL.

### An example: the start of the first section

| Time of day | Where the hours go |
|---|---|
| Morning (6 h) | Dark Cave 50%, Route 46 43%, Route 31 7% |
| Day (8 h) | Route 31 38%, Route 30 27%, Route 36 25%, Route 29 8%, Ruins' chamber 2% |
| Night (10 h) | Route 31 52%, Sprout Tower 25%, Route 30 23% |

Why it looks like this:
- **Mornings** are the bottleneck: Teddiursa (5%, Dark Cave) and Phanpy (5%, Route 46) only come out then, so the mornings are split almost evenly between the two.
- **Days** go to the routes, for Hoppip, Weedle, Growlithe and the others that need them. Route 29 is there for Sentret.
- **Dark Cave gets nothing by day, for now.** Dunsparce is there at every time of day, but only at 1%. On its own, the planner would give it almost half of every day. Played out both ways, that finished the section no sooner, while everything on the routes took longer. So by day Dark Cave waits until the routes have nothing left that's needed (`dayLast` in `sections.lua`). The mornings there count for Dunsparce too.
- **Nights** go where the night-only Pokémon are (Gastly, Hoothoot, Spinarak, Poliwag), and Sprout Tower is there for Gastly: 85% at night, against 5% on the routes.

Played out again and again with a new plan after every catch, the first section's hunt takes **915 days** on average.

The plan is worked out again whenever the needs change, after every catch, so the hours always follow what's still missing.

## 2. Picking a Spot

*(`modules/data/hunt.lua`)*

The plan says how many hours of a time of day each spot should get, not when. The bot keeps an account for every spot:

- **Every hour of hunting** adds each spot's planned share of that hour to what it's owed, and takes the hour off the spot it was spent at.
- **The next spot is the one that's owed the most** at the end of a stay (8 hours are counted ahead). So a spot with 50% gets half the hours, and one with 2% really gets its 2%, just rarely. The account is kept across restarts.
- **When it moves:** when the time of day changes, or when the spot has no hours in the plan any more. A trip (Pokémon Center, Mart, Joey) doesn't move it, so it doesn't hop between routes every few minutes.
- **Different meadows:** on a route with several patches of grass, it picks a random one for the whole stay, and another the next time. A stay ends when it hunts somewhere else or the time of day changes.
- **Waiting for a call:** caves have no phone signal. While the bot is waiting for Joey's rematch call (money for balls) or for a swarm, places where the phone can't ring count only **0.2×**.
- **What it hunts there, on the overlay:** the Pokémon only found on this map first (Route 29 by day: Sentret), then the ones only out at this time of day, then whatever is furthest behind.

`!locationodds` in the YouTube chat answers with the current shares.

## 3. The Catching Crew: Butterfree, Gastly and Zubat

*(`modules/data/team.lua`, `sweet_spot.lua`)*

To catch a shiny, the bot puts it to **sleep** and throws balls. **Butterfree** does that for almost everything. **Gastly** does it for the ones that can run away. A **Zubat** is the backup for a shiny that can't be put to sleep.

### Why sleep, and why Sleep Powder

The game's catch formula adds **+10 out of 256** for sleep or freeze, and nothing for paralysis, poison or burn (they were meant to add 5, a bug in Gen 2). A sleeping Pokémon also can't attack, can't Teleport away and can't flee. So the catcher's one job is a sleep move.

| | Sleep Powder | Hypnosis |
|---|---|---|
| Accuracy | 75% | 60% |
| Tries until it sleeps, on average | 1.33 | 1.67 |
| Chance it takes 3 or more tries | 6% | 16% |

Every missed try is a turn the shiny can hurt the catcher, and in the wild a turn it could run away or the battle could go wrong. Butterfree learns Sleep Powder at **Lv 15** (Caterpie → Metapod at 7 → Butterfree at 10). Measured over every target before Falkner, a Lv 15 Butterfree loses about 1% of its HP on average before the target is asleep. So the catcher is **always the Butterfree line**: a regular Caterpie is trained up, and a shiny Butterfree replaces it once one is caught. Gastly, which knows Hypnosis from the start, was the first idea, but Hypnosis lands 60% of the time against Sleep Powder's 75%.

**How far it's trained:** to the first level where it **outspeeds everything still wanted** in the section, so it acts before a wild Gastly's Hypnosis. Before Falkner that's soon after Sleep Powder, at Lv 15 to 18, depending on its own Speed DV.

**It doesn't stay there.** Butterfree leads the party, so it fights every wild Pokémon met on the walks between spots, errands and story steps that the bot doesn't run from ([section 6](#6-running-from-wild-pokémon) has the run rules). Nothing is lost: a higher level only makes it faster and harder to hurt.

### Why Zubat

The backup needs a move weak enough to never knock out even a Lv 2 target, but one that still hurts everything. The catch: **Gastly is a Ghost**, and Normal moves (Tackle, Scratch) do nothing to it. Zubat's **Leech Life** (Bug, 20 power) does a quarter damage to Gastly. That's tiny, but it's a hit that can't knock it out.

| Candidate | Target levels it can weaken safely (of 45 before Falkner) |
|---|---|
| **Zubat** (Leech Life) | **45** |
| Poliwag | 42 |
| Hoothoot, Rattata, Pidgey, Ledyba, Spinarak, Caterpie | 41 (no Gastly) |

Before Falkner it's trained to **Lv 8 to 10**, depending on its Attack DV: high enough to do the job in a few hits, low enough that a critical hit doesn't knock out a Lv 2 target. In the second section its best level moves up to **Lv 12**, where it learns **Bite**. It's **never sent into other fights** (Joey, trainers), since the EXP would push it past its level.

**Why it's only the backup:** weakening first used to be the normal way. But sleep already adds so much in Gen 2 that lower HP saves only a few balls, while the chip damage and the switching took minutes. A sleeping shiny Pidgey once took four.

### The trapper: Gastly, for the ones that run away

Some wild Pokémon run away on their own. The game keeps three lists (`data/wild/flee_mons.asm`) and checks them every turn, right before the wild Pokémon acts (`TryEnemyFlee`):

| List | Chance each turn | Pokémon |
|---|---|---|
| Always | 100% | Raikou, Entei |
| Often | 50% | **Teddiursa, Phanpy**, Cubone, Quagsire, Delibird, Articuno, Zapdos, Moltres |
| Sometimes | 10% | **Unown**, Magnemite, Grimer, Tangela, Mr. Mime, Eevee, Porygon, Dratini, Dragonair, Togetic, Umbreon, Snubbull, Heracross |

It **can't run** while it's asleep or frozen, while it's caught in Wrap or Fire Spin, or once **Mean Look** (or Spider Web) has trapped it. Mean Look's trap belongs to the Pokémon that used it: it ends when that Pokémon switches out.

Sleep alone isn't enough. Sleep Powder misses 1 time in 4, and after a miss a Teddiursa runs half the time: that's **about 1 in 7 lost before it's even asleep**, and the same again every time it wakes up. All told, roughly **1 in 4 or 5** shiny Teddiursa or Phanpy would get away. At 1 in 8,192 that's too many.

So the team gets a **trapper**: a **Gastly**. It knows Hypnosis from Lv 1 and learns **Mean Look at Lv 13**. It's picked only while the section still needs a Pokémon that can run away, before the specialists (so a shiny Gastly isn't used up as a fighter). Like the catcher and the Zubat, it may be a **regular** Pokémon until a shiny one can take over: the story catches a regular Gastly on Route 31 at night (5% of encounters there), right after the catchers are trained, so Butterfree's Sleep Powder can catch it the careful way (the starter's Normal moves can't touch a Ghost). If it's daytime, the hunt goes for one at night. A shiny Gastly takes over at the next Pokémon Center and only leads once it knows Mean Look; until then the catcher leads, as if there were no trapper. The trapper only takes a party slot while a target that runs away is hunted, or while it trains to Mean Look. Otherwise it waits in the box, so the future catcher and the HM slave keep their places.

**How far it's trained: speed.** Mean Look has to come first. When the wild Pokémon is the faster one, the game checks for running away at the very start of the turn, before ours moves. So the trapper is trained to Lv 13, **or to the level where it outspeeds every Pokémon that can run away still needed in the section** (at its highest level there, with the best Speed DV), whichever is higher. After that it gets no more EXP, and it never comes in as a switch-training partner. Night Shade at Lv 21 does no harm: the trapper never attacks a target that can run away. The section ahead decides the level:

| Runs away | Where | Highest level | Base Speed | Gastly level to always outspeed it |
|---|---|---|---|---|
| Teddiursa, Phanpy | Dark Cave, Routes 45-46 | 20 | 40 | 13 |
| Unown | Ruins of Alph | 5 | 48 | 13 |
| Snubbull, Magnemite | Routes 34-35, 38-39 | 18 | 30-45 | 13 |
| Quagsire | Ruins of Alph, Union Cave | 30 | 35 | about 20 |
| Delibird | Ice Path | 26 | 75 | about 30 |
| Mr. Mime | Route 21 (Kanto) | 30 | 90 | high 30s |

**Where a target that can run away is hunted, the trapper leads** (Teddiursa in Dark Cave, Phanpy on Route 46, Unown in the Ruins). It has to be out from the first turn: switching it in costs a turn in which the target can still run. When that shiny shows up:

1. **Mean Look.** From then on it can't run.
2. **Hypnosis** until it's asleep. A miss costs nothing now: it's trapped.
3. **Balls**, with no switching, which would end the trap. If it wakes up, Hypnosis again.

Gastly is close to untouchable there: Ghosts are immune to Normal moves, which is all a low-level Phanpy knows (Tackle, later Flail), and a Teddiursa only hurts it once it knows Lick (Lv 8).

A sleeping Pokémon at full HP gets a third of its catch rate plus 10 (out of 256):

| Per ball, asleep at full HP | Poké Ball | Great Ball | Ultra Ball |
|---|---|---|---|
| Teddiursa, Phanpy (catch rate 120) | 20% (about 5 balls) | 28% | 36% |
| Unown (catch rate 225) | 34% | 38% | 38% (the boost tops out at 255) |

Any other shiny on the same spot is caught the usual way: the catcher comes in and puts it to sleep. It can't run, so switching is safe.

## 4. Catching a Shiny, Turn by Turn

*(`modules/data/fighter.lua`, `catch_action`)*

Every turn, in this order:

1. **Not asleep?** The catcher uses its sleep move, as often as it takes. If the shiny wakes up, it's put back to sleep.
2. **Asleep? Balls, at once,** whatever its HP. No weakening first.
3. **Can't be put to sleep** (no sleep move left)? Then it's weakened to 40% HP before the balls, but only with a move that **can't knock it out in the worst case**:
   - the **top damage roll** (255/255),
   - a **critical hit** (×2 in Gen 2),
   - **every hit** of a multi-hit move,
   - and **25% on top** as a margin.

   The move also must not poison, burn, confuse or trap the shiny (damage after the turn), or lock ours into using it again. If the one out can't do that, the Zubat is switched in. If nobody can, balls.

**Which ball:** the bot works out how many throws each ball in the bag would take on average, and throws the **cheapest one that's less than one throw worse than the best**. A sleeping Teddiursa takes 5 Poké Balls, 3.6 Great Balls or 2.8 Ultra Balls on average, so it gets the Great Ball. A Pidgey takes 2.6 of any of them, so it gets the Poké Ball. A Level Ball counts with its real bonus for the levels, a Lure Ball with its bonus for fishing. Never a Master Ball.

**Why no weakening:** the catch formula multiplies by (3 × max HP − 2 × HP) ÷ (3 × max HP). That's a third of the catch rate at full HP, 73% of it at 40%. But sleep's +10 stays the same, the bag holds up to 99 balls, and a sleeping Pokémon doesn't run. A few more balls are quicker than several turns of careful chip damage, and they can't knock the shiny out.

Limits against loops, when it does have to weaken: at most 15 weakening turns (more if it heals itself), 3 in a row that don't bring it lower end the weakening, and at most 40 switches.

**A target that can run away** (Teddiursa, Phanpy, Unown...) with the trapper out goes differently (`flee_action`): **Mean Look** until it's trapped (the bot reads the trap from the game's memory: `wPlayerSubStatus5`, bit 7), **Hypnosis** while it's awake, then **balls** at full HP, and **no switching at all**. See [the trapper](#the-trapper-gastly-for-the-ones-that-run-away).

**A target that can end the battle with a move** gets the same treatment: **Roar** and **Whirlwind** (Growlithe knows Roar from Lv 1) and **Teleport**. Mean Look doesn't stop these (`BattleCommand_ForceSwitch` never checks for it), and a higher level barely helps: a Lv 5 Growlithe's Roar still ends the battle 80% of the time against a Lv 29 Butterfree. Only sleep stops them. So the one out puts it to sleep, re-sleeps it the moment it wakes, and throws balls, without switching, since every switch is a free turn for it. Growlithe's catch rate is 190, about 29% per Poké Ball asleep at full HP.

## 5. Battles

*(`modules/data/fighter.lua`)*

Every number in a battle comes from the game: types (with Gen 2's chart), the six stats, stat stages, STAB (×1.5), badge boosts, and the damage formula with its random roll (217-255 out of 255, 0.925 on average).

- **The move:** the one that knocks the opponent out in the fewest turns, counting its accuracy. In Gen 2 the *type* decides physical or special: Fire, Water, Grass, Electric, Psychic, Ice, Dragon and Dark use Special Attack, the rest Attack. So Ledian's Bug and Flying moves use its Attack of 35.
- **Stat moves** (Leer, Growl, Swords Dance, ...) only when they save at least one turn, counting a miss as a lost turn, and only when ours lasts that long. Curse and Belly Drum only against trainers, never in a wild fight; Belly Drum also counts the half of its HP it costs, and a Ghost's Curse is never used.
- **Switching:** a switch gives the enemy a free hit, so only when it's clearly worth it:
  - the Pokémon out can't knock the enemy out this turn;
  - another one has a matchup better by more than 0.5 (a matchup is the share of the enemy's HP it takes per turn minus the share of its own it loses, plus 0.5 for striking first with a knockout);
  - and that one takes less than half its HP from the incoming hit.
- **After a faint:** the best matchup of those still standing. The trainer's "change Pokémon?" offer is taken when it helps.
- **New moves:** see *Which moves it keeps* below.
- **Menus are read, not guessed:** which question a YES/NO box asks comes from the game's own routine (learn a move, stop learning, change Pokémon). Anything else is answered NO. Text is moved on with A, never B, because B would cancel an evolution.

### Which moves it keeps

*(`modules/data/moveset.lua`)*

The bot doesn't keep "the four hardest hits". It keeps a set of four that works together, and judges every new move against the four it already has.

**The move index.** All 251 moves of Gold, Silver and Crystal are rated from the game's own move table:

- **Attacks (156):** their expected damage for this Pokémon, from the same damage formula as in battle. That covers power, accuracy, STAB, its own Attack or Special, multi-hits and recharge turns, measured against a typeless opponent of its level. A few things the formula can't see are added on top:
  - Rage ×0.6, Rollout ×0.7 and Wrap-type moves ×0.8, because they lock it in or hit weakly;
  - Thrash and Outrage ×0.85, because it's confused afterwards;
  - drain moves ×1.15 and Quick Attack ×1.1;
  - high critical-hit moves ×1.18 (Slash, Razor Leaf, Crabhammer, Karate Chop, Cross Chop, Aeroblast, Razor Wind), since they crit 1 in 4 instead of 1 in 16.
- **Everything else (95 moves with 70 kinds of effect):** each kind has a role and a value, as a share of the set's best attack, because a setup move is only as good as what it sets up. Some examples:
  - a heal (Recover, Softboiled, Milk Drink) 50%, Rest 30%;
  - Swords Dance 45%, Curse 40%, Belly Drum 35%: only for a Pokémon whose best hit is physical;
  - sleep 60% × accuracy, paralysis 30% × accuracy, confusion 20% × accuracy;
  - **never:** Leer, Growl, Tail Whip, Focus Energy, Splash, Selfdestruct and Explosion, and Whirlwind, Roar and Teleport, which end a wild battle with no EXP.

**A set's score:**
- **Attacks:** the best one counts in full, the second 35% (only 10% if it's the same type as one it already has), the third 15%, the fourth 10%.
- **Status moves:** a second move with the same role counts a quarter.
- **Its own type, and two attacks:** a set with an attack of the Pokémon's own type gets a quarter of its best attack on top, and one with fewer than two attacks loses 30% of it. Without this, TMs like Earthquake and Curse took a Feraligatr's last Water move.
- **Pairs that work together** add a bonus:

| Pair | Why |
|---|---|
| Rest + Sleep Talk (or Snore) | it keeps attacking while Rest has it asleep |
| Hypnosis + Dream Eater | Dream Eater only works on a sleeping enemy |
| Defense Curl + Rollout | Defense Curl doubles Rollout's power |
| a setup move + Rest or a heal | the boost lasts through the heal |
| Mean Look + Perish Song | – |
| Rest + Thrash/Outrage (a **minus**) | the confusion can't be slept off |

**Each new move** is tried in each of the four slots. It's learned only when the best swap raises the score by 2% or more; otherwise the game's "stop learning?" is answered YES. Several moves offered at the same level are judged together: Snorlax gets Snore and Rest both at 36, and Snore alone has no partner yet.

**Locked moves never go:**
- an HM move, for anyone;
- the catcher's sleep move (a more accurate one takes its place);
- the trapper's Mean Look and sleep move;
- the Zubat's weakest hit, its Leech Life.

Level-up moves turned down are gone for good, since Crystal has no Move Reminder.

Six lines levelled from Lv 5, as the bot decides (only level-up moves, no TMs):

| Line | Its four at the end | The decisions that matter |
|---|---|---|
| Totodile → Feraligatr (Lv 58) | Bite, Slash, Hydro Pump, Screech | Bite for Leer (21), Slash for Rage (38), Hydro Pump for Water Gun (58); Scary Face turned down |
| Gastly → Haunter (Lv 48) | Hypnosis, Lick, Night Shade, Dream Eater | Night Shade for Spite (21; Lick stays as the second Ghost hit), Dream Eater pairs with Hypnosis (39); the trapper keeps Mean Look |
| Snorlax (Lv 57) | Belly Drum, Rest, Body Slam, Headbutt | Rest for Amnesia (36) – the Belly Drum boost lasts through it; Body Slam for Tackle (43); Rollout and Hyper Beam turned down |
| Pidgey → Pidgeot (Lv 61) | Wing Attack, Quick Attack, Agility, Sand-Attack | Wing Attack for Tackle (33); Whirlwind never |
| Geodude → Graveler (Lv 48) | Defense Curl, Rollout, Rock Throw, Earthquake | Rollout pairs with Defense Curl (34), Earthquake for Magnitude (41); Selfdestruct and Explosion never |
| Teddiursa → Ursaring (Lv 59) | Rest, Snore, Slash, Faint Attack | Rest (29), then Snore pairs with it (49); Thrash turned down – it confuses, and Rest can't fix that |

The log says why each time, e.g. *"Ursaring learns Snore in place of Lick (moves 132 -> 143: pairs: Snore lets it hit while Rest has it asleep)."*

### Moves by role in battle

- **Asleep:** Sleep Talk, else Snore, in any battle.
- **Against trainers only:**
  - **Rest** at 40% HP or less, when a full HP bar outlasts three of their hits (two asleep, one more).
  - **Other healing moves** at 50% or less, when they give back more than a hit takes. Recover, Softboiled and Milk Drink count as half its HP; Moonlight, Morning Sun and Synthesis as a quarter, to be safe. They come before a potion, since they're free.
  - **Sleep or paralysis**, once per enemy Pokémon, on one that would win the straight fight: it knocks ours out in fewer turns, or in as many and moves first. Paralysis only on a faster one, and never Thunder Wave on a Ground type.
- **Wild fights and training** stay as they were: the hardest hit, and stat moves only when they save a turn.

## 6. Running From Wild Pokémon

When it isn't catching or training, the bot runs, and it also runs mid-fight when:

- the wild one has a **super-effective move that really hurts**: one expected to take 25% or more of our HP. A Lv 2 Spearow's Peck on Butterfree does 1-2 HP, so that's no reason to run;
- it has a move that can **poison, put to sleep or paralyse** (burn is rare enough to risk);
- **nothing of ours can hurt it**;
- ours is at **25% HP or less**, or out of PP for every damaging move.

Fixed-damage moves (Seismic Toss, Sonic Boom, Super Fang) don't count as super effective: type doesn't change them. The check runs when it appears and again every turn.

## 7. Training

*(`modules/data/fighter.lua`, `modules/play.lua`)*

- **The target:** the next big fight's top level **+2**. Falkner's Pidgeotto is Lv 9, so team members are trained to **Lv 11**.
- **Alone or switch-training:** a trainee fights alone only when all of these hold:
  - its best move, at the lowest roll and without a critical hit, takes at least 25% of the enemy's HP;
  - it wins before losing half its HP;
  - it has the PP;
  - and fighting alone is **more EXP per second** than switch-training.

  Otherwise it **switch-trains**: it leads, and the starter (or another teammate who can win) comes in and finishes the fight, so both share the EXP. The seconds come from the logs: about 6 to find the next one, 5 a turn, 4 for the end of a battle, 7 for a switch, 40 for a Pokémon Center trip.
- **Where:** the map that gives **this trainee the most EXP per second** right now (`training_spot`, `exp_rate`). For every encounter slot of every map in the section at that time of day (the game's 30/30/20/10/5/4/1% slots), the bot counts:
  - the EXP: base EXP × level ÷ 7 (Gen 2), **all of it** when the trainee wins alone, **half** when a partner has to finish (both fought), **none** when the bot runs (a poison move, a super-effective move: the same rules as the battle itself);
  - the time: the walk to the next encounter (the map's encounter rate), the battle's turns, its end and the switch, with the same seconds as the alone-or-switch decision above.

  So a Flying-type goes where Bug and Grass types live and a Grass-type where the Geodude are. A trainee only runs from wild Pokémon that can **poison, paralyse or put it to sleep**, because the teammate coming in would take that free hit: Spinarak at night costs a Weedle a third of its encounters. A super-effective move doesn't matter (the teammate takes it), and a trainee with no attack yet, like a Lv 5 Hoppip before Tackle, still switch-trains for half the EXP. Before each round of paces the bot works it out again, so as the trainee gets stronger (fights alone, kills faster) the map moves with it, but only to one at least 20% better, so it doesn't go back and forth. Spots are rated **at full PP**: a move that's run out comes back at the next Center, so a spent Bite doesn't make the current route look worse. Example, a Lv 8 Pidgey in the morning: Route 31 at about 170 EXP a minute, Route 36 140; at Lv 16, Route 36 is the better one (about 210 a minute).
  - **While hunting too:** when someone is in training (the headbutter, a new catcher...), the hunt goes to that trainee's best EXP map instead of the planned spot, and goes back once it's trained. A swarm still comes first, and so does catching a missing catcher. Shinies met on the training map are caught as always.
  - A map that opens with the story (Slowpoke Well, Ilex Forest) is a training spot once it's open.
  - Training doesn't go to Ilex Forest for its Big Mushrooms. For the headbutter Slowpoke by day:

    | Slowpoke | Ilex Forest | Union Cave B1F | Route 33 | Slowpoke Well |
    |---|---|---|---|---|
    | Lv 7 | 59 EXP/min | 106 | 96 | 53 |
    | Lv 25-33 | 185 | 322 | 289 | 134 |

    Ilex gives about 58% of the best rate: training it to Lv 34 there would take about 3.8 hours instead of 2.2, for about one mushroom. The mushrooms come with the shiny hunt in Ilex anyway (section 10). The switch is there if wanted: a section's `grind` map in `sections.lua` takes all the training, a swarm still first.
- **Only fights worth the time:** on a training spot the bot knows its EXP a minute. A fight is only worth it if its EXP beats what the extra seconds over a run (about 4) earn there on average; otherwise it runs. A Lv 35 trainee gets about 16 EXP from a Lv 2 Rattata alone, or 8 shared, while the 10 to 15 extra seconds are worth about 30 on that spot, so it runs. A Lv 5 Bellsprout in one Gust is about 46 EXP, so it fights. And a trainee that can't hurt the wild one never lets a teammate switch into one that can poison, paralyse or put it to sleep: a Gastly's Hypnosis kept the teammate asleep for 7 turns, for half of a Lv 5 Gastly's EXP.
- **Who never comes in for EXP:** the Zubat, the trapper and the headbutter. More levels would take the Zubat past its safe level, the trapper past the one it needs and the Slowpoke into a Slowbro too early.

### The gym leader, and the rival

*(`modules/play.lua`, `modules/data/story.lua`, `modules/data/story_steps.lua`)*

- **Gym trainers during the story, the leader after the hunt.** The leader's win marks every trainer in the gym as beaten, so they come first, for their money and EXP: Abe and Rod before Falkner; the Twins, Al, Benny and Josh before Bugsy. The leader himself waits until **every shiny the section holds is caught and evolved**. Beating him ends the section.
- **Then the fight:** the team is trained to his top level +2 (Falkner's Pidgeotto Lv 9: **Lv 11**; Bugsy's Scyther Lv 16: **Lv 18**), healed at a Pokémon Center, and the leader is talked to.
- **A loss** (a leader fight can't be lost without a whiteout): back at the Center, **2 more levels** of training, then the fight again. After 5 whiteouts on one fight it gives up on that try and [starts over from a Pokémon Center](#when-it-gets-stuck). A lost story trainer with no training step of its own (a Rocket in Slowpoke Well) trains its fighters 2 levels past the lowest of them first, on the map of the last training step before it. A lost optional trainer (one on Route 32) is left for the next run.
- **The rival in Azalea** stands by the gate to Ilex Forest. Slowpoke Well's Rocket boss turns his scene on, and his battle starts on either of two tiles in front of the gate. Ilex Forest's wild Pokémon belong to the second section, so he's fought in the story, before the hunt: trained to Lv 18 (his Bayleef is Lv 16, the same as Bugsy's Scyther), healed, then walked into on purpose. Until then those two tiles are walls for the planner, so no walk stumbles into him early.
- **Elm's aide's egg** (Togepi) comes right after Falkner, at the Violet Pokémon Center. With six in the party he says the party's full, so the bot first puts one in the PC, the last one the team needs (often the trapper). The egg keeps its slot until it hatches, after about 2,500 steps. Taking it is what opens Route 32.
- **One-time gifts are soft-reset for a shiny** (*`modules/data/soft_reset.lua`*), the way a player does it:
  1. Save in the game.
  2. Wait a random moment, so each try differs. The bot never steps through frames on purpose.
  3. Take the gift and read its DVs at once; an egg's are fixed the moment it's given.
  4. Shiny: save again and keep it. Not shiny: soft reset (A+B+Start+Select), Continue, and again.
  - It never resets without a fresh save first.
  - On the title screen it only presses Start, so the erase-save and clock-reset combos can't happen.
  - The Togepi egg is the normal 1 in 8,192, so expect thousands of resets: days at 1x. The Odd Egg is shiny about 1 time in 7.
  - The same routine does the starter, Bill's Eevee, Tyrogue, Dratini, the Game Corners' prizes (Abra, Cubone, Wobbuffet, Porygon) and the ones that stand on the map (Sudowoodo, the Rocket hideout's Electrodes, Snorlax, Lugia). The red Gyarados is always shiny; there it only resets if the catch fails.

## 8. Picking the Team

*(`modules/data/team.lua`)*

- **Three fighters: the starter and two specialists, or three specialists.** Specialists are shiny catches, picked once Falkner is beaten. The starter is one candidate among them, so if three shinies make a clearly better team, the starter goes to the box (and gets no TMs or held items there). Every possible set of three is scored, from the 15 strongest species (the best copy of each, so four Golems don't crowd out a Gengar), on three parts, a third each:
  - **level** (a trained, evolved one counts; a Lv 36 beats a Lv 20);
  - **coverage**: the types the three hit for double (+0.35 each), shared weaknesses (−0.5 each), two of the same main type (−4.5), and how strong their final forms are;
  - **roles**: each fighter is physical or special by the better of Attack and Special of what it becomes, if that stat is at least 70. Feraligatr (Attack 105, Special 79) counts as physical, whatever its Water type. Ledian (35 and 55) counts as neither: its Bug and Flying moves use the 35. A physical and a special one together +3, each beyond two of one kind −2.25, so a heavy physical starter pulls the specialists towards special attackers. At the first weight (+1), a simulation on the run's own Pokémon at Lv 40 still picked three physical attackers; at +3 it picks Feraligatr, Haunter and Weepinbell;
  - **rarity**: half of log₂(30 ÷ its best encounter chance): 0 for a 30% Pokémon, 1.3 for a 5% one or rarer (capped at 5%: a 1% Dunsparce, a weak fighter, otherwise benched Feraligatr on rarity alone); the starter (never found wild) counts 1. A rare shiny beats a common one of the same strength.
- **A new team only when it's 8% better**, so it doesn't swap over small differences. A change means a trip to a Pokémon Center: the PC swap, then training the newcomer.
- **The HM slave** has to learn Cut at least; then a point for each HM the story needs, half for Fly, a quarter for Flash, and a bit for being a weak fighter. In practice: the first shiny Sentret (as Furret), replaced only by a shiny Krabby (as Kingler: Cut, Surf, Strength and Whirlpool).
- **The catcher, the trapper and the Zubat** follow their own rules (section 3): the Butterfree line, the Gastly line and Zubat only, a shiny replacing a regular one.

## 9. Healing and Potions

*(`modules/data/walker.lua`, `fighter.lua`)*

After every battle, if the lead is under **30% HP** or anyone has a status:

1. **Before the first badge:** the nearest Pokémon Center, always. Cherrygrove and Violet are never far.
2. **In a cave, tower or forest:** a low lead with healthy teammates **fights on**, even if it faints; the walk out costs more.
3. **A Center within 150 steps:** go there.
4. **None that close:** the bag (Antidote, potions).
5. **Still low or poisoned:** the nearest Center, however far.

**While hunting, a shiny can come at any moment,** so the bot is stricter then:
- the **sleep move is always full**: if any of its PP is used, a Center within 150 steps refills it first;
- nobody starts hunting under **90% HP**.

**PP:** out of PP in every attack (or the catcher out of its sleep move): the nearest Center, however far. Two or more at half their PP or less, or the lead down to its **last 3 PP** in its attacks: a Center within 150 steps. A lead that nearly has no PP left can't win alone any more, so without this it runs from most fights as "not worth it".

**Walking right past a Center:** when a walk passes within **2 steps of a Center's door**, the bot pops in if the lead is under **60% of its PP or HP**, anyone else is under **50%** of either, or anyone has fainted (a fresh catch on its way to the PC doesn't count). It costs about 15 seconds and saves walking back later. Two examples: Zubat had spent all its Bite PP, walked through Violet City past the Center, and ran out of Leech Life one fight later on Route 31; and Croconaw, the training partner, walked past the Violet Center at about 30% HP and was sent back there after one fight.

**Potions in battle**, only in battles it can't or won't run from:
- the one out is at **25% HP or less**;
- the enemy's next hit could knock it out;
- the potion heals **more than that hit takes**. Otherwise it's a turn lost for nothing, again and again;
- at most **3 a battle**.

The potion is the smallest one that fills it up, else the biggest there is. Never Energy Powder or Energy Root (they lower friendship); a Full Restore only when it's all there is. In the first section a teammate that isn't the starter may simply faint near a Center: the Center heals it for free.

## 10. Money: Joey and the Mart

*(`modules/data/joey.lua`, `mart.lua`)*

**Why Joey:** a trainer pays 4 × his class's base × his last Pokémon's level. Joey's rematch (before the Goldenrod flypoint) is a Lv 4 Rattata: 4 × 4 × 4 = **$64**. It's the only money that keeps coming before the first badge.

- His number goes into the phone the first time the bot meets him after beating him.
- When he calls, he wants a rematch **2 times in 3**. That sets a daily flag, gone at the next day's reset, so the bot goes when he calls.
- Calls come about every 27 minutes in places with phone signal (the game's timer runs 20, 10, 5, 3 minutes with a 50% roll each time). With Joey as the only caller, that's up to about **35 rematches a day, ~$2,200**, or $95 an hour. Once the swarm callers' numbers are in the phone, they share the calls.

**Balls first:**
- the bag is kept close to **99 balls**: as soon as the money above the floor buys a lot of 10, the bot heads for the nearest Mart;
- then Joey's rematches carry on until there's a **$100,000** cushion.

A shiny with a hard catch rate must never meet a near-empty bag.

**At the Mart**, the way a player does it (talk, BUY, item, how many, YES):
- potions up to 5 (any kind counts);
- Antidotes up to 3;
- then Poké Balls with whatever is left;
- never going under **$500**;
- balls alone only when it can get at least 10.

The total the game asks for is checked against the bot's own sum before YES.

**While evolving or levelling**, Joey is looked after the same way, and the Pokémon in training **leads his battle**: alone when it can win safely (all the EXP; a trainer's battle gives 1.5 times a wild one's), else a teammate comes in on the first turn and both share the EXP, as in switch-training.

### From the second section: Big Mushrooms and the phone

*(`modules/data/item_farm.lua`, `callers.lua`, `mart.lua`)*

- **Big Mushrooms instead of Joey.** A wild Paras holds a Big Mushroom 2% of the time; it sells for **$2,500**.
  - Paras lives in Ilex Forest, which belongs to the second section's hunt anyway.
  - When a battle starts, the bot reads what the wild Pokémon holds. It catches a regular one only when the item is worth it: its sale value minus about 3 balls ($600) is at least $1,000, or the item helps a fighter by at least 3%.
  - It keeps 5 balls back for shinies and needs room in the Items pocket.
  - At the next Pokémon Center, before the Mart, it takes the item through the party menu and releases that Pokémon in the PC. The release never touches a shiny, an egg or a team member.
  - The Mart sells Big Mushrooms, TinyMushrooms, Nuggets, Pearls, Stardust and Star Pieces before it buys.
  - **Supply:** Paras is 5% of Ilex Forest's encounters and holds a Big Mushroom 2% of the time, so **one per ~1,000 Ilex encounters**. Each one pays for 12 Poké Balls, and the second section has 34 shinies to catch. So the bot never grinds for money; the mushrooms come with the hunt.
- **The phone keeps only what pays.** A trainer's calls are shared with every other trainer in the phone, about one call every 27 minutes in all.
  - Before the Goldenrod fly point, only Joey's own calls give rematches ($64 each). After it, Ralph pays best: about $444 an hour. Next come Anthony ($391), Alan ($379 plus Fire Stones) and Joey ($355).
  - From the second section the bot takes **Ralph's** number, for his Qwilfish swarm calls, and deletes **Joey's** in the Pokégear. The mushrooms pay for the balls.
  - With Ralph alone in the phone, every call is his, so a swarm comes about twice as fast. While a swarm is still awaited, maps where he can't call (his own Route 32, caves without signal) count less when it picks a spot and for training.
  - **Anthony's** number (Dunsparce) and **Arnie's** (Yanma) are taken the same way, only while their Pokémon is still needed.
  - Ralph is deleted once a shiny Qwilfish is caught, unless he's the best rematch trainer by then.
  - **Wednesday mornings** (4-10 AM), before the Goldenrod fly point, the bot phones Ralph through the Pokégear. That's the only way to a rematch with him then, worth $400. It calls from a map with signal that isn't Route 32, then goes to fight him. After Goldenrod it doesn't call: calling would block his own rematch calls that day.

## 11. Walking

*(`modules/data/world.lua`, `walker.lua`, `walk_loop.lua`)*

- **The map** is built from the game's own data: every map's blocks and collision, warps, connections, ledges, and the event flags that open the way (Sudowoodo, the badge guard on Route 32).
- **Routes** are planned like a player would walk them: around trainers it hasn't fought, around tall grass when it's not hunting, over ledges only downhill.
- **On every arrival** the walker checks the map data against the game's collision for the tiles around the player, and stops rather than walk on a wrong map.
- **Interruptions** (a phone call, someone stopping you, a door putting it a step off) make it plan again from where it really is. Script text is moved on with B, which never says YES to anything.
- **Hunting** means walking a **loop round the edge of the grass** (or cave floor) where it starts, up to 7×7 tiles, at most 24 steps. On a route with several meadows it picks one for the whole stay. Never a door, stairs, a ledge, ice or the edge of the map. Which tiles can give an encounter is the game's own rule (tall grass, long grass, water, and every cave floor tile but ice).

### When it gets stuck

*(`modules/data/guard.lua`, `recover.lua`, `supervisor.lua`)*

Nobody is there to help, so the bot watches itself. A guard looks for progress all the time: the player's position, battles starting or ending, HP, money, items, new lines in the log. After **10 minutes without any**, or when something goes wrong in its code, it stops what it was doing and recovers:

1. A soft reset that was cut short: back into the saved game.
2. A battle that's still going: run from a wild Pokémon, fight a trainer. A wild shiny is never touched here, it's caught first.
3. Open menus and questions: backed out of.
4. A walk to the nearest Pokémon Center to heal, and from there the bot starts again.

### Items lying about, and what people give

*(`modules/data/items.lua`)*

The bot picks up what lies around in the world: the **178 item balls** and the **85 hidden items**. In Gen 2 you find a hidden item by facing its spot and pressing A; the Itemfinder only points at it. It also collects what **people give away**, and buys the **department stores' TMs**. Where everything is and when it's given comes from the game's own maps and scripts. Whether it's still there comes from the game's own flags, so nothing is looked for twice, and a loaded savestate is right straight away.

**People who give items** (found in their scripts; only the plain ones, 28 in the game):
- **TMs:**
  - Roar on Route 32, Rock Smash on Route 36, Headbutt in Ilex Forest, Sweet Scent, Hidden Power, Sludge Bomb, Steel Wing, Psychic, Dream Eater, Sandstorm;
  - **Curse** only at night (the script checks the time).
- **Held items:**
  - Quick Claw (National Park), Mystic Water (Cherrygrove), Charcoal (Azalea), King's Rock, BlackGlasses and others;
  - **the weekday siblings, on their day only:** Monica's Sharp Beak on Mondays, Tuscany's Pink Bow on Tuesdays, Wesley's BlackBelt on Wednesdays, Arthur's Hard Stone on Thursdays, Frieda's Poison Barb on Fridays, Santos' Spell Tag on Saturdays, Sunny's Magnet on Sundays.
- **Only plain givers.** Anyone whose script does more than give an item and set its own "given" flag is never asked or walked to: most of those are optional, and talking to them early could move the story along or change it. Left out:
  - people who take or give a Pokémon, an item or money (Randy hands you Kenya, the Nightmare man takes it, the Goldenrod trade lady);
  - quest and story people (the Power Plant manager, Kurt, Elm, Mr. Pokémon, Bill's grandpa, the Fast Ship, the Radio Tower, the Magikarp rater, the Moomoo farm, the lottery);
  - anyone who moves people, sets a scene, warps or clears flags;
  - anyone whose condition the bot can't read, like the Return lady's weekly flag.
  
  Key items, gym leaders, the Bug-Catching Contest gate and anyone who battles are left out too.
- **Only once their script's conditions are met.** The bot follows each giver's script the way the game runs it, and asks only once the event flags it checks are set: the Rock Smash man needs Sudowoodo out of the way, Charcoal needs the Farfetch'd chase done. Before that, they're never asked or walked to.
- Someone who still gives nothing (a check the bot can't read, like the Sandstorm woman's friendship one) is asked again 6 hours later, and that's remembered across restarts.

**When:**
- **On arriving in a map:** every item or gift on it whose spot is at most 40 steps away, nearest first. A **TM is picked up however far** it is on that map.
- **An errand when the hunt picks a new spot:** the nearest TM still lying or given anywhere it can walk to. If there's none, and it has **$25,000** or more, a department store with a TM it hasn't got:

| Store | TMs (one of each, cheapest first) |
|---|---|
| Goldenrod Dept. Store 5F | Thunderpunch, Fire Punch, Ice Punch, and Headbutt / Rock Smash as the story goes on |
| Celadon Dept. Store 3F | Hidden Power, Sunny Day, Protect, Rain Dance, Sandstorm |

  It always keeps **$20,000** after buying, and visits a store at most once a day. A spot behind Cut, Surf or the story waits until the way is open.

**Room in the bag:**
- The Items pocket holds 20 kinds and the Balls pocket 12. More of a kind it already has always fits, and TMs have a pocket of their own.
- Pickups leave **3 kinds free** in the Items pocket for the Mart's potions. Things the bot never uses are only picked up while **7 kinds** are free.
- An item without room is left where it is, and the log says so.

**Berries** come from the fruit trees beside its path, up to 4 steps off it.

**Not on the way to a Center.** Something it couldn't get (no way there, no room) is left alone for 30 minutes.

The log says each one, e.g.:
- *"Picked up TM Rollout (Route35 item ball, 75 steps off the way)."*
- *"Got TM Roar (Route32 (given), 7 steps off the way)."*
- *"Bought TM Headbutt, TM Ice Punch, TM Thunderpunch at the Goldenrod Dept. Store for $8000."*

### TMs: who learns which

*(`modules/data/tms.lua`)*

A TM breaks after one use in Gold, Silver and Crystal, so each goes to whoever gains most. "Gains" means how much it raises that Pokémon's move score, see *Which moves it keeps*. Only the team's fighters (the starter and the specialists) learn TMs, only TMs their species can learn, and never over an HM move.

- **Until the Elite Four** (fewer than 8 Johto badges), TMs stay in the bag unless a fighter in the party gains enough from one right now. The thresholds come from a gym-by-gym simulation: every TM reachable by each section, on the starter and the likely specialists at that section's level.
  - **A TM there's only one of** (an item ball, a gift, a gym leader's): **40%** or more. In the simulation that's things like Mud-Slap for a Phanpy with only Tackle and Flail (+143%), or Sludge Bomb for Weepinbell (+118%); the same TMs usually still go to the same Pokémon at the Elite Four anyway.
  - **A TM a store sells** (Goldenrod Dept. Store, Celadon Dept. Store, the Game Corners): **20%** or more. Another one can be bought, so there's no reason to keep it. Most early big gains are Headbutt on a Pokémon whose level-up moves are weak (Teddiursa, Sentret, Hoothoot: +60-70%).
  
  Each store TM is bought once for the collection, and again only when a fighter wants it.
- **A Headbutt user from the second section on.** Someone on the team must know Headbutt for the Headbutt trees. If nobody in the party does, TM Headbutt (sold in Goldenrod) goes to the fighter it costs least, whatever the gain. That Pokémon then never forgets it, the same as an HM move.
- **With 8 badges, facing the Elite Four** (and after), they're shared out: the biggest gain first, everyone's gains worked out again after each, as long as one gains at least 2%. In the test with Feraligatr and Snorlax: Earthquake to Feraligatr for Scratch (+29%), Curse to Feraligatr for Bite (+21%), Shadow Ball to Snorlax for Headbutt (+7%).
- **Only the team's fighters** (the starter and the specialists) learn TMs.
- **The attacking HMs count too:** Surf, Strength, Waterfall and Fly; Cut, Flash and Whirlpool are too weak. An HM isn't used up, so any number of fighters can learn it. But an HM move can't be forgotten again (only the Move Deleter in Blackthorn City can do that), so it takes **20%** or more, before the Elite Four and at it. Surf on a Lv 40 Feraligatr is **+36%**: it's its best hit until Hydro Pump at Lv 58, and as good as Hydro Pump after that (95 power that always hits against 120 that hits 80% of the time). For Kingler, Surf barely helps: Water is a special type in Gen 2, and Kingler's Special is low.
- **Teaching** goes the way a player does it: START, PACK, the TM/HM pocket, the TM (the game keeps the TM under the cursor in `wCurItem`), USE, YES to "Teach X to a POKéMON?", the Pokémon, YES to "Delete an older move?", the move to forget. Any other question is answered NO. The bot does it before its next walk, one TM at a time, with the party read again after each.

The log says e.g. *"Taught TM Earthquake to Snorlax in place of Defense Curl (moves 35 -> 85, +147%: its best hit now) - a major upgrade, not kept for the Elite Four."*

### Held items

*(`modules/data/held.lua`)*

The team's fighters, the starter and the specialists, each hold the item that helps them most. It comes from the bag, or from another fighter. The bot checks this before each walk, and at the Mart's counter before it sells anything. Each item's effect is the game's own (`ItemAttributes`); what it's worth is measured against the Pokémon's moves (see *Which moves it keeps*):

| Item | Worth |
|---|---|
| Type boosters (Charcoal, Mystic Water, NeverMeltIce, Pink Bow, Magnet, ...: ×1.1 on one type) | exactly what ×1.1 on its moves of that type adds to its set; nothing without such a move |
| Leftovers | 8% (a sixteenth of its HP back every turn) |
| Scope Lens | 6% (critical hits twice as often) |
| Quick Claw | 5% (moves first about 1 turn in 4) |
| King's Rock, BrightPowder | 4% |
| Focus Band, Gold Berry | 3% |
| MiracleBerry, Berry, the status berries | 1-2.5% |
| Amulet Coin | the starter's: double prize money from Joey's rematches |
| Cleanse Tag, Smoke Ball, Everstone | never (fewer wild Pokémon is the opposite of a hunt) |

The biggest gain goes first, one item per Pokémon, as many as the bag has. An empty-handed Pokémon takes anything that helps. One that already holds something only swaps for 2% more, so items aren't shuffled back and forth. Giving goes through the Pack the way a player does it: START, PACK, the item, GIVE, the Pokémon, YES to "switch items?". It uses the menu code of the user bot's tested potion routine.

The log says e.g. *"Gave Pink Bow to Ursaring to hold (its Normal hits +10%, +9%)."*

## 12. The PC and Evolutions

*(`modules/data/pc.lua`, `evolve.lua`)*

- **The PC:** deposits first, then withdrawals, only in the current box: changing boxes saves the game, so that prompt is answered only on the bot's own save.
- **Never a shiny released:** the only release is a regular Pokémon caught for its item ([Big Mushrooms](#from-the-second-section-big-mushrooms-and-the-phone)), never a shiny, an egg or one still holding something. In every other visit, in a Pokémon's PC menu (WITHDRAW or DEPOSIT, STATS, RELEASE, CANCEL), A is pressed only with the cursor on the first entry; every YES/NO at the PC is answered NO; and the species under the cursor is checked before anything happens.
- **Evolutions** happen one at a time: the spare copy is fetched from the PC, put in front, and trained on [the map with the most EXP a second for it](#7-training), until it evolves on its own level-up.
- **Which copy goes how far:** with several copies of a species, the one that will train fastest gets the evolution with the most levels to train (Pidgeot at Lv 36 before Pidgeotto at 18), and the slowest stays as it is. "Fastest" is the **EXP it still needs to reach its line's target level ÷ its attacking stat (base + DV)**, using the better of Attack and Special of what it becomes. The EXP comes from the species' growth rate, the game's own table, and the copy's real EXP. The attacking stat is how fast it wins. A Lv 5 Poliwag with Attack DV 15 needs 11,600 EXP to Lv 25 over 80 = 145; a Lv 9 one with DV 2 needs 11,316 over 67 = 169, so the strong one goes further even though it's 4 levels behind. A Lv 20 Pidgey with DV 2 and a Lv 5 one with DV 15 come out about even on the way to Lv 36. A stone step trains no levels, so Poliwhirl (Lv 25) and Poliwrath (Lv 25, then a Water Stone) tie; then the one that holds up the gym gets the faster copy. **With a friendship evolution ahead** (Crobat), a copy already at 220 friendship is the one that evolves, and on a tie the friendlier one does. Two Lv 22 Golbats at 255 and 156 friendship: the 255 one becomes Crobat at its next level-up, while the 156 one would need many more levels. Once a copy is in training it stays the one in training until it's done, so the bot doesn't swap copies as the levels change.
- **The backup stays a Zubat.** It's always the copy of its species that doesn't evolve, so other Zubats, or new catches, become Golbat and Crobat. Its evolution is also stopped with B in every section, as a safety net: it gets no EXP past Lv 10 anyway. The trapper may evolve: it never attacks, and a Haunter keeps Mean Look and Hypnosis. Without this, the Zubat was once put on the way to Crobat, trained past its level, and a Lv 2 Zubat had to be trained as the new one.
- **The keepers:** the copy of each form that has to stay is stopped with B when it starts to evolve, like a player would. Twins with the same DVs share a fingerprint, so the bot counts how many copies of each stay.
- **Stones:** not built yet. The copy that needs one waits in the box.
- **Friendship (Crobat):** level-ups and steps raise it, and it evolves on a level-up at 220 or more.

## 13. The Odds on the Overlay

*(`launcher.lua`)*

Everything the overlay calls out comes with its real odds:

| Callout | How it's worked out | Said when |
|---|---|---|
| **Drought** | (8,191 ÷ 8,192)<sup>n</sup>: the chance to go *n* encounters without a shiny | it passes 1 in 10, 1 in 100, 1 in 1,000 |
| **Lucky shiny** | 1 − (8,191 ÷ 8,192)<sup>n</sup>, *n* since the last one | 1 in 20 or rarer |
| **Streak** | the shares multiplied: a 50% Pidgey 11 times in a row is 0.5<sup>11</sup> | it passes 1 in 1,000, 10,000, 100,000, a million |
| **One Pokémon never shiny** | its encounters ÷ 8,192 | 5 times over its odds, then at every whole number |
| **DV record** | how many of the 65,536 DV sets add up to that much or more (or less) | 56+ or 4− of 60, about 1 in 936 |
| **Perfect / 0/0/0/0** | 1 of 65,536 each | always |
| **Four of a kind** | 14 of 65,536 (not counting those two): 1 in 4,681 | always |
| **Almost shiny** | Defense, Speed, Special 10, Attack wrong: 8 of 65,536, 1 in 8,192 | always |
| **Milestones** | 5,000, 10,000, 50,000 and every 100,000 encounters, the 1,000th of one Pokémon, the 5th, 10th, 20th, 30th... shiny of one | when reached |

After midnight there's a recap of the day: encounters, shinies, Joey's money, and the longest streak with its odds.
