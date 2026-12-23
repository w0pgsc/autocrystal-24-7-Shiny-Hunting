# The basics

## Is the stream really live?

Yes. What you see is the game running right now, at normal speed. Nothing is recorded, sped up or cut. The in-game clock follows real time (CET), so it's night in the game when it's night there.

## Is anyone controlling the bot?

No. Once it's started, the bot plays on its own:
- it plays the story;
- it works out where and when to hunt;
- it builds its team, and replaces members when a better shiny comes along;
- it trains, evolves, earns its own money, shops, heals and sorts the PC;
- when it gets stuck, it finds its own way out.

Nobody sits at the controls. What was decided beforehand are the rules it follows, like "no breeding" or "every team member ends up shiny".

## Is the game modified?

No. It's the normal English Pokémon Crystal. The bot presses buttons and reads the game's memory, the same numbers the game itself uses. It never changes them.

## Is the bot cheating?

No. Every wild shiny is a real 1 in 8,192 encounter, met by walking, fishing or headbutting like you would. No savestates to retry an encounter, no fast-forward.

There are two places where it soft-resets, the way players do it, with a real save in the game and the game's own reset:
- **Pokémon you only get once**, like the starter or Sudowoodo. See "What about Pokémon you only meet once?"
- **Rounds of the Bug-Catching Contest** that end without a shiny. See "How does the bot hunt in the Bug-Catching Contest?"

## What happens if a shiny runs away or faints?

It's gone, like it would be for you, and the hunt for that Pokémon starts again. The bot does a lot to stop that from happening: it puts the shiny to sleep first, doesn't attack it, and then throws balls until it's caught.

Some Pokémon run away on their own. Teddiursa and Phanpy do it half the time, every turn they're awake. Unown does it 1 time in 10. Where those are hunted, a **Gastly** leads and uses **Mean Look** first, so they can't run.

# The odds

## What are DVs?

Every Pokémon in Gen 2 has four hidden values from 0 to 15: Attack, Defense, Speed and Special. Higher ones make it a little stronger, up to 30 stat points at Lv 100. The HP value is built from the other four.

In Gen 2, DVs also decide whether a Pokémon is shiny, its gender, its Hidden Power and, for Unown, its letter.

## Why exactly 1 in 8,192?

A Pokémon is shiny when its **Defense, Speed and Special DVs are all 10**, and its **Attack DV is 2, 3, 6, 7, 10, 11, 14 or 15**:

> 1/16 (Defense) × 1/16 (Speed) × 1/16 (Special) × 8/16 (Attack) = **1/8,192**

The DVs are rolled when the encounter starts, so every wild Pokémon has the same chance, whatever its species or level.

## How many encounters does a shiny take?

On average **8,192**, but luck swings it a lot. The chance to have found at least one:
- **50%** after 5,678 encounters
- **63%** after 8,192 encounters
- **90%** after 18,863 encounters
- **99%** after 37,726 encounters

A hunt that takes three times the average happens about once in 20 hunts.

That's for *any* shiny. For one particular Pokémon, divide by how often it shows up: one that makes up 5% of encounters needs 8,192 ÷ 0.05 = **163,840 encounters** on average.

## What do the percentages mean?

They say how many of a place's encounters are that Pokémon. Grass and caves have **seven slots** for each time of day, with fixed chances:

> 30% · 30% · 20% · 10% · 5% · 4% · 1%

A Pokémon's percentage is the sum of its slots. Dunsparce in Dark Cave only has the last one, so it's 1% of all encounters there. Teddiursa has the 5% slot, and only in the morning (4-10 AM).

What that means for one shiny on average, hunting non-stop on one route:
- **30%:** 27,307 encounters, 7.6 days
- **20%:** 40,960 encounters, 11.4 days
- **10%:** 81,920 encounters, 23 days
- **5%:** 163,840 encounters, 46 days
- **4%:** 204,800 encounters, 57 days
- **1%:** 819,200 encounters, 228 days

A Pokémon that only appears at one time of day takes longer. The morning is 6 of 24 hours, so a 5% morning Pokémon like Teddiursa needs about **213 full mornings** in Dark Cave.

## How fast is normal speed?

Measured on the stream:
- **Grass:** 145-160 encounters an hour, about 23 seconds each. About 3 seconds are walking, the rest is the battle and running away.
- **Dark Cave:** 128 an hour. Caves have fewer encounters per step, so there's more walking.
- **Sprout Tower:** 85 an hour, with even fewer encounters per step.

## What does a shiny's Hidden Power look like?

Always one of two types. It depends on the Attack and Defense DVs, and a shiny's Defense is always 10:
- Attack 2, 6, 10 or 14: **Grass**
- Attack 3, 7, 11 or 15: **Dragon**

Its power is **49** with an Attack DV under 8, and **69** with 8 or more.

## Why are there no shiny female starters?

In Gen 2 the Attack DV also decides the gender. Starters are female 1 time in 8, and only with an Attack DV of 0 or 1. A shiny never has those, so a shiny starter is always male. The same goes for Eevee.

For other species, this many shinies are female:
- **25% female species:** 1 in 4
- **50% female species:** 1 in 2
- **75% female species:** 3 in 4

And **Unown:** its letter comes from the DVs too, and a shiny one can only be an **I** or a **V**. Before Falkner only the letters A-K exist, so the stream's first shiny Unown will be an I.

## How likely is the catch?

Very likely, because the bot carries plenty of balls and a sleeping Pokémon can't run. It puts the shiny to sleep and then throws right away, without wearing it down first.

The chance per ball on a sleeping Pokémon at full HP:
- **Pidgey, Hoppip** and other easy ones: 38% with a Poké Ball
- **Gastly:** 29% with a Poké Ball
- **Teddiursa:** 20% with a Poké Ball, 28% with a Great Ball, 36% with an Ultra Ball
- **Scyther:** 10% with a Poké Ball, 16% with an Ultra Ball

In Gen 2 only **sleep and freeze** make a Pokémon easier to catch. Paralysis, poison and burn were meant to help too, but a bug in the game stops them from working. If the shiny wakes up, it's put to sleep again.

## How rare are perfect DVs, almost shinies and four of a kind?

There are 65,536 possible DV combinations:
- **Perfect (15/15/15/15):** 1 in 65,536
- **0/0/0/0:** 1 in 65,536
- **Four of a kind** (like 7/7/7/7, not counting those two): 1 in 4,681
- **Almost shiny** (only the Attack is wrong): 1 in 8,192, as rare as a shiny itself

# Time

## Why is it so slow?

Because it runs at normal speed and every shiny is a real 1 in 8,192. At about 150 encounters an hour, a 30% Pokémon takes about a week of non-stop hunting, and a 1% one over seven months. That's the point of the challenge.

## Does a shiny lead slow the hunt down?

A little. Your own shiny sparkles every time it's sent out, and that adds **90 frames, 1.5 seconds**, to every battle. On grass, that's about 9 encounters an hour fewer, or **6%**.

The bot keeps shiny leads anyway, because the whole team is meant to be shiny.

## How long will it take?

From a fresh start, on average:
- **The first phase** (everything before Falkner): about **923 days**
- **The whole challenge:** about **3,843 days**, ten and a half years

That covers everything the bot does: the hunt for wild Pokémon, the soft resets, the Bug-Catching Contest, training, evolving and the story.

Type **!eta** in the YouTube chat for the current estimate. It changes with every shiny.

## How does the bot hunt in the Bug-Catching Contest?

Scyther and Pinsir **only** exist in the Bug-Catching Contest in National Park, at 5% each. It runs on **Tuesday, Thursday and Saturday**, and a round lasts **20 minutes**, about 57 encounters.

With one round per contest day, one shiny Scyther would take about 18 years on average. So the bot saves in front of the officer, plays a round and soft-resets if nothing shiny was caught. Then the contest is open again. It does this for **6 hours on every contest day** and goes back to the normal hunt afterwards. A round with a shiny catch is played to the end and saved.

That's about 133,000 contest encounters a year, or roughly **1.8 years for both** on average. The story doesn't wait for them. These numbers are calculated, not measured yet.

## What are swarms, and why does the bot answer the phone?

Some trainers call to tell you about a swarm. Until midnight, that Pokémon is suddenly common:
- **Hiker Anthony:** Dunsparce in Dark Cave, 40% instead of 1%
- **Bug Catcher Arnie:** Yanma on Route 35, 30% instead of 1%
- **Fisher Ralph:** Qwilfish on Route 32, 15% with the Old Rod and 65% with the Good Rod, instead of only with the Super Rod

For Yanma that's 27,307 encounters instead of 819,200. So the bot takes these trainers' numbers when it needs their Pokémon. The other reason to pick up is Youngster Joey, who pays for the Poké Balls.

# The rules

## Why no breeding?

Because every shiny should be found, not bred. In Gen 2, a shiny parent makes shiny eggs **1 in 64** instead of 1 in 8,192.

Without breeding, some Pokémon can't be had: the baby Pokémon that only come from eggs (Pichu, Cleffa, Igglybuff, Smoochum, Elekid, Magby), and every form of a Pokémon the game only gives you once. There's one Eevee, for example, so only one of its forms. Those count as out of reach.

## What about Pokémon you only meet once?

The starter, Sudowoodo, Raikou, Entei, Suicune, Lugia, Ho-Oh and gifts like Eevee or Shuckle: the game gives you each of them once. So the bot does what players do. It saves, checks the Pokémon and **soft-resets** until it's shiny.

At normal speed that's 8,192 resets on average, about **4.7 days per Pokémon**. The red Gyarados is always shiny, so it takes no resets.

**Raikou and Entei** take longer, because they roam and have to be found again after every reset. The estimate for both together is about **2 months**.

## Why no Gengar, Machamp or Alakazam?

They only evolve by trading, and the bot plays alone. So trade evolutions are left out: Gengar, Golem, Machamp, Alakazam, Politoed, Slowking, Steelix, Scizor, Kingdra and Porygon2.

# The bot

## Why does it go back to the same route so often?

Because that's where the Pokémon it still needs are. For every phase the bot works out how many hours each place should get, so that the slowest Pokémon is found as early as possible. Then it goes to the place that's furthest behind its hours. After every catch, it plans again.

This is the plan for the first phase, with nothing caught yet:
- **Morning (4-10 AM):** Dark Cave 50%, Route 46 43%, Route 31 7%
- **Day (10 AM-6 PM):** Route 31 38%, Route 30 27%, Route 36 25%, Route 29 8%, Ruins of Alph 2%
- **Night (6 PM-4 AM):** Route 31 52%, Sprout Tower 25%, Route 30 23%

The mornings go to Dark Cave and Route 46 because Teddiursa and Phanpy only appear then. During the day, Dark Cave waits until the routes have nothing left to catch.

Type **!locationodds** in the YouTube chat for the current plan.

## Why does it run from some wild Pokémon?

Because a fight that isn't a catch or training costs time, and a fainted or poisoned Pokémon costs a walk to the Pokémon Center. The bot checks every wild Pokémon when it appears and again every turn. It runs when:
- it has a **super-effective move that really hurts**, 25% of our HP or more;
- it can **poison, paralyse or put to sleep**;
- **nothing of ours can hurt it**, like a Gastly against Normal moves;
- ours is at **25% HP or less**, or out of PP.

## Does the bot catch every shiny?

Only the ones it still needs, for this phase or a later one. Any other shiny is counted and posted, and then the bot runs from it. An extra one would only fill up the boxes.

## Why does it keep fighting Youngster Joey?

Because he's the bot's main income before the first badge, and a Poké Ball costs $200.
- **What he pays:** $64 per win, plus some EXP.
- **How often:** he calls for a rematch many times a day. That adds up to about $95 an hour.
- **What it's for:** the bot keeps the bag near **99 balls**, so a shiny never meets an empty bag. After that it saves up to **$100,000**.

## Why does the bot catch with a Butterfree?

Because of **Sleep Powder**. A sleeping Pokémon is easier to catch, and it can't attack or run away.

Butterfree learns it at Lv 15, and it hits 75% of the time. Hypnosis, the move the other early Pokémon have, only hits 60%. Butterfree is also fast: the bot trains it until it moves before everything it still wants to catch there, so the shiny is asleep before it can do anything.

At the start this is a normal Butterfree, and so is the Gastly with Mean Look. The bot needs both from the first hours, long before it finds shiny ones. As soon as it catches a shiny Caterpie or Gastly, it trains that one and swaps it in.

## Can I run the bot myself?

There are two bots. The **autocrystal user bot** is free and hunts shinies for you in BizHawk, on Gold, Silver and Crystal: [get it on GitHub](https://github.com/w0pgsc/autocrystal-Shiny-Hunting-Toolkit). The guide is in <#readme>, and new versions are posted in <#releases>.

The bot that plays the whole game on the stream isn't public.

## Where do I get notified about shinies?

Pick your pings in <#roles>. There's one for every shiny, one for clips, one for perfect DVs and one for new versions of the user bot.
