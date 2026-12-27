# Gold Advisor Forever

Gold Advisor Forever (GAF) is a World of Warcraft: Forever addon that finds which of your crafts make a profit at live Auction House prices, then helps you buy the materials, craft, post and see what you really earned. It also plans the cheapest way to level a profession to 300.

It is the Forever edition of [Gold Advisor Midnight](https://github.com/crystaltech/GoldAdvisorMidnight) (this repository's `main` branch, for Retail), rebuilt for Forever's simpler crafting: no ranks, Multicraft or Resourcefulness, every craft makes a fixed amount.

> **Beta.** Gold Advisor Forever is still being tested, so please report anything that looks wrong.

## What it covers

- 553 stackable and cooldown strategies across Alchemy, Blacksmithing, Cooking, Enchanting, Engineering, First Aid, Leatherworking, Mining (smelting) and Tailoring.
- Optional BoE gear: **Settings > Pricing > Include BoE gear** (off by default) adds about 1,100 gear recipes. Gear sells one at a time, so scan before crafting; the Posting tab posts one piece per press.
- Quests, bind-on-pickup items and other crafts that can't be sold are left out.

## Features

**Know what to do next**

- **Today** lists your next steps in order: collect mail, scan, post, craft, buy, and up to three good crafts to try. Nothing happens until you click.
- Set how many of a craft to **keep in stock** (right-click it on the Strats tab) and Today tells you when to make more.
- Suggestions are sized for the most profit: no more than your last scan had materials for, and at most a quarter of your gold on one item. Point at a card for its profit, crafting time and bag slots.
- Item tooltips show craft cost, profit, how many you own and how well the item sells.

**Prices you can trust**

- Prices come from your own scans and from vendors, or you can set your own for materials (turn it on in Settings). Missing prices are shown as missing, never guessed.
- Materials are priced for the exact quantity you need, ignoring bait listings and never assuming unlisted items exist.
- A short price jump doesn't count as profit: GAF counts on selling at no more than 1.25 times an item's usual price, once it has seen prices on two earlier days.
- Your faction's Auction House and the neutral one in the goblin towns each keep their own prices and cut. **Sell at** compares them, and says when a vendor pays more.
- Crafting an intermediate yourself is planned when it is cheaper than buying it.
- The Legacy **Master Chef** perk counts in Cooking profits.
- Recipes your character hasn't learned are dimmed and left out of price scans (untick **Skip unlearned recipes in scans** in the scan menu or under **Settings > Pricing** to scan them too).

**Buy, craft, post**

- **Queue** and **Shopping** combine the materials for everything you plan to craft, check them against your gold and show what your other characters already have.
- The Queue warns when a recipe needs a station (an anvil, forge or lab) you are not standing at.
- **Posting** matches the lowest real listing and never undercuts it. It can also cancel and repost auctions that were undercut. Gear with a random suffix ("of the Monkey") is priced against the same suffix only.
- **History** shows what you bought, crafted, posted and sold, on the Auction House or to a vendor, with your realized profit.

**Plan ahead** (in the **Tools** menu)

- **Leveling**: the cheapest path to 300 for each profession from live prices, with a shopping list sized for unlucky skill-ups.
- **Recipes to Learn**: recipes you don't have yet that would make a profit, quickest to pay back first.
- **Waylaid Crates** and **Craftsman's Writs**: the cheapest way to complete each one.
- **Camp Items**: what each one does and what it costs to buy or craft.
- **Cooldowns**: recipe cooldowns across your characters.
- **Mail to alts**: sends materials and crafts to your other characters at a mailbox, starting with what their Queue still needs. One press sends one mail, never with gold.
- **Disenchanting**: what the gear in your bags is worth disenchanted, sold or given to a vendor (disenchant values are estimates), and a button that disenchants the pieces you tick, one click each. It also lists crafts worth making just to disenchant.

GAF works on its own. With TradeSkillMaster installed, it also shows TSM's sale rates.

## Installation

1. Download `GoldAdvisor_Forever-<version>.zip` from a `forever-v…` release on the [Releases page](https://github.com/crystaltech/GoldAdvisorMidnight/releases), then copy its `GoldAdvisor_Forever/` folder to `World of Warcraft/_forever_/Interface/AddOns/`, replacing any previous version.
2. Start the game, or restart it if it was running (`/reload` doesn't find new files), and make sure **Gold Advisor Forever** is enabled in the AddOns list.
3. Use `/gaf` to open the addon, then scan once at the Auction House.

## Getting started

1. Open GAF with `/gaf`. The first time, it opens on the **Today** tab.
2. Press **Open** to open each of your professions once, so GAF knows which recipes you have.
3. At an auctioneer, press **Scan prices**. Scan as often as you like: everything follows the newest prices.
4. Today now suggests good crafts. Queue one, or pick your own on the **Strats** tab and press its gold **Queue** button, which names the number of crafts. Start small: a profit is an estimate until the item sells.
5. Buy the materials from **Shopping**, then craft from **Queue**.
6. Post your crafts from **Posting**, and check **History** to see what really made gold.

## Markets

Forever has one Auction House per faction on each megaserver, plus a neutral one shared by both factions in the goblin towns (for example Booty Bay and Gadgetzan), which takes a larger cut.

GAF keeps separate prices for each market and switches automatically when you open an Auction House. It counts a 5% cut at the faction Auction Houses and 15% at the neutral ones. To plan for a market you are not standing at, change **Settings > Pricing > Auction House**.

## Leveling planner

`/gaf level` (or **Tools > Leveling**) shows the cheapest recipe to craft at each skill, how many crafts to plan for, and a shopping list for the whole climb. Recipes are compared by what they cost after selling the results to a vendor, and parts are made instead of bought when that is cheaper. Crafts are planned with the usual skill-up chances (orange always, yellow and green sometimes, grey never), and the counts cover unlucky streaks so you reach max skill.

The plan uses recipes you know, trainer recipes and recipes vendors sell for gold. Tick **Also use recipes from drops and quests** to include the rest; GAF tells you when that would save a lot.

Trainers are listed for both factions. Visit your trainers and recipe vendors with GAF installed: it records what they teach and sell, at what skill and price, and adds the trainer's map pin.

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

- Estimated profit doesn't include deposits you lose when an auction expires. History does count them.
- Some recipes have no known source yet, so Recipes to Learn can't say where to get them.
- The interface is English only.

## Support

- [Release history](https://github.com/crystaltech/GoldAdvisorMidnight/releases) (Forever releases are tagged `forever-v…`)
- Discord: https://discord.gg/v7vsCKCsFh
- For unexpected results, run `/gaf check` at the Auction House and include its output, or open `/gaf log`, reproduce the problem, then use `Copy All` and include the text.

Trainers, recipe sources, farming spots and Merchant's Favor amounts come from the [WoW-Professions](https://www.wow-professions.com/forever) WoW: Forever guides; some trainers and gathering zones come from the Icy Veins guides. Neither site is affiliated with this addon or endorses it. World of Warcraft and WoW: Forever are trademarks of Blizzard Entertainment. This addon is not affiliated with or endorsed by Blizzard Entertainment.
