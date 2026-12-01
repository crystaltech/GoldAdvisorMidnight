# Gold Advisor Forever

Gold Advisor Forever (GAF) is a World of Warcraft: Forever addon for comparing crafting profits with live Auction House prices, then shopping for, crafting, posting and tracking the profitable ones. It also plans the cheapest way to level a profession to 300.

It is the Forever edition of [Gold Advisor Midnight](https://github.com/crystaltech/GoldAdvisorMidnight) (this repository's `main` branch, for Retail), rebuilt for Forever's simpler crafting: no ranks, Multicraft or Resourcefulness, every craft makes a fixed amount.

> **Alpha.** Gold Advisor Forever is new, so please report anything that looks wrong.

## What it covers

- 553 stackable and cooldown strategies across Alchemy, Blacksmithing, Cooking, Enchanting, Engineering, First Aid, Leatherworking, Mining (smelting) and Tailoring.
- Optional BoE gear: **Settings > Pricing > Include BoE gear** (off by default) adds about 1,100 gear recipes. Gear sells one at a time, so scan before crafting and post it yourself.
- Quests, bind-on-pickup items and other crafts that can't be sold are left out.

## Features

- Scans live commodity and item prices from the Auction House
- Dims recipes your character hasn't learned and leaves them out of price scans (untick **Skip unlearned recipes in scans** in the scan menu or under **Settings > Pricing** to scan them too)
- Calculates material cost, buy-now cost, net revenue, profit, return and break-even price
- Prices materials for the exact quantity you need, ignoring bait listings and never assuming unlisted items exist
- Knows Forever's markets: your faction's Auction House and the cross-faction neutral Auction House in the goblin towns, each with its own prices and cut
- Uses vendor prices for vendor materials, including prices you see at vendors in game
- Counts the Legacy **Master Chef** perk in Cooking profits
- Warns in the Craft Queue when a recipe needs a station (an anvil, forge or lab) you are not standing at
- Plans intermediate crafting when it is cheaper than buying
- Craft Queue with combined Shopping, a gold check, Quick Buy and confirmed crafting progress
- Posting tab: post what you crafted at the lowest listing (never undercutting), and cancel and repost undercut auctions
- History tab: what you bought, crafted, posted and sold, with realized profit and suggestions
- **Leveling planner**: the cheapest path to 300 for each profession from live prices, with a shopping list sized so you reach max skill even with unlucky skill-ups
- Shows TradeSkillMaster sale rates when TSM is installed
- Tracks recipe cooldowns across your characters

## Installation

1. Download `GoldAdvisor_Forever-<version>.zip` from a `forever-v…` release on the [Releases page](https://github.com/crystaltech/GoldAdvisorMidnight/releases), then copy its `GoldAdvisor_Forever/` folder to `World of Warcraft/_forever_/Interface/AddOns/`, replacing any previous version.
2. Launch the game or run `/reload`, then enable **Gold Advisor Forever**.
3. Use `/gaf` to open the addon, then scan once at the Auction House.

## Basic workflow

1. Select a profession, then a strategy.
2. Open that profession's window once on the crafter so GAF knows which recipes it has.
3. Choose the starting craft count.
4. Scan prices at the Auction House you will buy and sell at.
5. Review profit, return, break-even price and materials.
6. Click `Add to Queue`, then use the `Shopping` and `Craft Queue` tabs.
7. Post your crafts from the `Posting` tab, and check `History` to see what really made gold.

## Markets

Forever has one Auction House per faction on each megaserver, plus a neutral one shared by both factions in the goblin towns (for example Booty Bay and Gadgetzan), which takes a larger cut.

GAF keeps separate prices for each market and switches automatically when you open an Auction House. It counts a 5% cut at the faction Auction Houses and 15% at the neutral ones. To plan for a market you are not standing at, change **Settings > Pricing > Auction House**.

## Leveling planner

`/gaf level` (or **Leveling** in the tools) shows the cheapest recipe to craft at each skill, how many crafts to plan for, and a shopping list for the whole climb. Crafts are planned with the usual skill-up chances (orange always, yellow and green sometimes, grey never), and the counts cover unlucky streaks so you reach max skill.

Visit your trainers and recipe vendors with GAF installed: it records what they teach and sell, at what skill and price, which makes the plan exact. Until a trainer is seen, its recipes are planned from the skill where they turn yellow.

## Commands

```text
/gaf
/goldadvisor
/gaf level [profession]
/gaf check
/gaf log
/gaf settings
/gaf help
```

- `/gaf` or `/goldadvisor` toggles the main window.
- `/gaf level` opens the leveling planner, optionally for a profession (`/gaf level cook`).
- `/gaf check` runs a self-check (client, markets, Auction House data, Legacy perks, TSM) and keeps the results for a support request.
- `/gaf log` opens the Debug Log; `/gaf settings` opens Settings; `/gaf help` lists the commands.

## Known gaps

- The trainer list shows Alliance apprentice trainers only; trainers you visit are recorded for both factions.
- The interface is English only.

## Support

- [Release history](https://github.com/crystaltech/GoldAdvisorMidnight/releases) (Forever releases are tagged `forever-v…`)
- Discord: https://discord.gg/v7vsCKCsFh
- For unexpected results, run `/gaf check` at the Auction House and include its output, or open `/gaf log`, reproduce the problem, then use `Copy All` and include the text.

Trainer locations are from the Icy Veins profession guides. World of Warcraft and WoW: Forever are trademarks of Blizzard Entertainment. This addon is not affiliated with or endorsed by Blizzard Entertainment.
