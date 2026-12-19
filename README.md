# Countdown to Ceremorphosis

*The tadpole is not a gift. It is a clock.*

A Baldur's Gate 3 mod that makes the tadpole in your head an actual threat. Every tadpoled party member is infected with ceremorphosis from the start of the game, and each long rest brings them closer to becoming a mind flayer. Run out of time and your character's story ends, while your companions die or turn on you. Cure attempts, mind shields, elixirs, the Astral Prism and the tadpoles themselves can buy you time, at a price.

Real talk though this a fixed and expanded version of the original Countdown to Ceremorphosis by Cheek (Acorntail), made with their blessing. Original mod: https://www.nexusmods.com/baldursgate3/mods/14672Real talk though this a fixed and expanded version of the original Countdown to Ceremorphosis by Cheek (Acorntail), made with their blessing. Original mod: https://www.nexusmods.com/baldursgate3/mods/14672Real talk though this a fixed and expanded version of the original Countdown to Ceremorphosis by Cheek (Acorntail), made with their blessing. Original mod: https://www.nexusmods.com/baldursgate3/mods/14672Real talk though this a fixed and expanded version of the original Countdown to Ceremorphosis by Cheek (Acorntail), made with their blessing. Original mod: https://www.nexusmods.com/baldursgate3/mods/14672

## Requirements

- [BG3 Script Extender](https://github.com/Norbyte/bg3se)
- [Mod Configuration Menu](https://www.nexusmods.com/baldursgate3/mods/9162) (MCM), loaded **before** this mod

## Features

### The disease

- **A clock for every character.** Each infected character keeps their own day count. It goes up only when you long rest while they're travelling with you. Companions who leave keep their day frozen until they come back, and dead characters don't progress until revived. Characters you haven't recruited yet aren't infected until they join, and then start at Day 1. The Ceremorphosis Progression status shows how many days they've been infected. It goes up by one every long rest they spend with you, even while the disease is waiting for the Dream Visitor. It's only a count for you to keep track by; the disease's stage is set separately.
- **Days to Live.** By default you survive 7 long rests; the next one is your last. You can set this from 7 to 28, and the seven stages stretch to fit.
- **The end.** When your own character runs out of time, the game is over. Companions who run out first either die permanently or become hostile mind flayers (your choice).
- **The cure.** Killing the Netherbrain ends the disease for good.

| Stage | Name | Effect |
|---|---|---|
| 1 | Infection | Disadvantage on Intelligence and Wisdom saving throws |
| 2 | Incubation | -1 INT, WIS; -2 to one random other ability |
| 3 | Malaise | -2 CON; -3 to one random other ability |
| 4 | Myalgia | -3 INT, WIS, CON; -4 to one random other ability |
| 5 | Pyrexia | -5 CON, INT, WIS; -6 to one random other ability |
| 6 | Fugue | -6 INT, WIS, CHA |
| 7 | Liquefaction | -7 INT, WIS, CON |

The random penalty never hits an ability the stage already lowers, and it's rerolled whenever a character reaches a new stage. If any ability score drops to 0 or below, the character dies.

### Using the tadpole costs you

Drawing on the tadpole (tadpole powers, tadpole reactions, illithid dialogue options) gives **Symptoms Worsened**: -1 to every ability score per stack until the next short or long rest. By default, every 2 stacks gained in a single day also push the disease forward one extra day at the next long rest.

### Buying time

- **Suppressing symptoms.** Eating a tadpole for a new power, the Astral Prism's protection, and (with partial ceremorphosis) an Absorb Intellect kill cancel or halve your current stage's ability penalties until the next long or short rest. Suppression never raises scores above normal.
- **Cure attempts.** The game's attempts to remove the tadpole (Volo, the githyanki creche's infirmary, Auntie Ethel and others) each stop progression on the next long rest. Entering the Astral Prism does the same.
- **Mind shields.**
  - The reworked **Ring of Mind Shielding** gives immunity to Charmed and Frightened and resistance to Psychic damage, and doubles how long the disease takes. The wearer can't use their tadpole at all: no tadpole powers, and illithid dialogue options automatically fail.
  - **Psionic Ward Armour** and the **Silver Sword of the Astral Plane** do the same for githyanki.
  - **Thought Shield**, **Fiendish Resilience: Psychic** and Minsc's new **Boo's Protection** also slow the disease. They don't block the tadpole, but using it strips the resistance until the next long rest.
  - Each slowing effect doubles the time again, but only on nights when the character hasn't used their tadpole.
- **Elixir of Psychic Resistance.** Left untouched by tadpole use, each elixir holds back one future long rest. Held-back rests are spent every other night. For Minsc, it lets Boo guard his mind completely.
- **Partial ceremorphosis.** Tadpole powers no longer worsen symptoms, and eating tadpoles no longer suppresses them. Killing with Absorb Intellect does instead.

## Settings (MCM)

| Setting | Options | Default |
|---|---|---|
| Days to Live | 7 to 28 long rests | 7 |
| Progression Start | From the start / after the Dream Visitor's first visit / after the second | From the start |
| Severity of Worsened Symptoms | 0 to 2 stacks per use | 1 |
| Symptoms Worsened Per Extra Day | 0 to 3 (0 = off) | 2 |
| Tadpoles Suppress Symptoms | On / Off | On |
| How well are symptoms suppressed? | Full / Partial, rounded up / Partial, rounded down | Partial, rounded up |
| How long are symptoms suppressed? | Until long rest / Until short rest | Until long rest |
| Allow Cure Attempts | On / Off | On |
| Affect Companions | On / Off | On |
| Companion Options | Death / Transformation | Transformation |

## Installation

1. Install the Script Extender and Mod Configuration Menu.
2. Install the mod's `.pak` with your mod manager, placing it after Mod Configuration Menu.
3. Adjust the settings in MCM.

The mod is safe to add to an existing playthrough. Your party starts at Day 1, and past Dream Visitor visits are detected. Saves from earlier versions are converted automatically. Removing it mid-playthrough is not recommended.

## Compatibility

- Base-game stats (tadpole powers, githyanki items, warlock features, the elixir) are patched at load time by adding to what's already there, so other mods' edits to them are kept.
- The Ring of Mind Shielding's item entry is untouched; only its passive is replaced. Other mods that replace that passive conflict; load this one after them.

## Repository layout

```
CountdownToCeremorphosis/
├── Localization/English/Ceremorphosis_English.loca.xml   all in-game text
├── Mods/CountdownToCeremorphosis/
│   ├── meta.lsx
│   ├── MCM_blueprint.json                           settings menu
│   └── ScriptExtender/
│       ├── Config.json
│       └── Lua/
│           ├── BootstrapServer.lua / BootstrapClient.lua
│           ├── Ceremorphosis_Server.lua             disease logic
│           └── Ceremorphosis_Shared.lua             load-time stat patches
└── Public/CountdownToCeremorphosis/Stats/Generated/Data/
    ├── CERE_Status.txt                              stages, penalties, suppression
    └── CERE_Passives.txt                            disease passive, mind shields
```

To build the `.pak`, pack the `CountdownToCeremorphosis` folder with [BG3 Modders Multitool](https://github.com/ShinyHobo/BG3-Modders-Multitool) or [LSLib](https://github.com/Norbyte/lslib). To log what the script is doing, set `CERE_DEBUG = true` near the top of `Ceremorphosis_Server.lua`; lines are prefixed `[CERE_DEBUG]` in the Script Extender console.

## Credits

- **Cheek (Acorntail)**: the original Countdown to Ceremorphosis