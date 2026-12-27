-- GoldAdvisor_Forever/Data/GatheringData.lua
-- Materials a character can gather for the profession guide's "Farm yourself"
-- list. Hand-maintained from the node tables of the Icy Veins WoW Forever
-- Mining, Herbalism and Skinning guides (November 2026): the minimum gathering
-- skill of the lowest node that gives the item, and its main zones (Forever
-- renamed and added zones, so Classic data does not fit). Only facts are kept.
--
-- items[itemID] = { profession, skill (nil: no fixed skill), { zones... } }
-- Gems, rare drops and scarce materials are left out: no node reliably gives them.
-- Skinning has no per-leather skill: it needs 5 x the creature's level from
-- level 20 (lower below that), so leather tiers carry zones only.
local ADDON_NAME, GAM = ...

local STARTING_ZONES = "All starting zones"

GAM.GatheringData = {
    -- Skill lines of the gathering professions (SkillLine.db2).
    skillLines = { Mining = 186, Herbalism = 182, Skinning = 393, Fishing = 356 },
    items = {
        -- Mining: ore and stone. Bars come from these by smelting (Mining recipes).
        [2770] = { "Mining", 1, { STARTING_ZONES, "Zephras Isle", "Mulgore", "The Barrens", "Dun Morogh",
            "Elwynn Forest", "Tirisfal Glades", "Durotar" } },                                -- Copper Ore
        [2835] = { "Mining", 1, { STARTING_ZONES, "Zephras Isle", "Mulgore", "The Barrens", "Dun Morogh",
            "Elwynn Forest", "Tirisfal Glades", "Durotar" } },                                -- Rough Stone
        [2771] = { "Mining", 65, { "Ashenvale", "The Barrens", "Redridge Mountains", "Loch Modan",
            "Hillsbrad Foothills", "Wetlands", "Riverglades" } },                             -- Tin Ore
        [2836] = { "Mining", 65, { "Ashenvale", "The Barrens", "Redridge Mountains", "Loch Modan",
            "Hillsbrad Foothills", "Wetlands", "Riverglades" } },                             -- Coarse Stone
        [2775] = { "Mining", 75, { "Arathi Highlands", "Thousand Needles", "The Barrens", "Hillsbrad Foothills",
            "Stranglethorn Vale", "Redridge Mountains", "Riverglades" } },                    -- Silver Ore
        [2772] = { "Mining", 125, { "Arathi Highlands", "Desolace", "Stranglethorn Vale", "Thousand Needles",
            "Alterac Mountains", "Badlands", "Riverglades" } },                               -- Iron Ore
        [2838] = { "Mining", 125, { "Arathi Highlands", "Desolace", "Stranglethorn Vale", "Thousand Needles",
            "Alterac Mountains", "Badlands", "Riverglades" } },                               -- Heavy Stone
        [2776] = { "Mining", 155, { "Arathi Highlands", "Badlands", "Stranglethorn Vale", "Tanaris",
            "The Hinterlands", "Thousand Needles" } },                                        -- Gold Ore
        [3858] = { "Mining", 175, { "The Hinterlands", "Tanaris", "Azshara", "Desolace", "Badlands",
            "Searing Gorge" } },                                                              -- Mithril Ore
        [7912] = { "Mining", 175, { "The Hinterlands", "Tanaris", "Azshara", "Desolace", "Badlands",
            "Searing Gorge" } },                                                              -- Solid Stone
        [7911] = { "Mining", 230, { "Winterspring", "The Hinterlands", "Burning Steppes", "Eastern Plaguelands",
            "Un'Goro Crater", "Azshara" } },                                                  -- Truesilver Ore
        [11370] = { "Mining", 230, { "Burning Steppes", "Searing Gorge", "Blackrock Depths", "Molten Core" } }, -- Dark Iron Ore
        [10620] = { "Mining", 245, { "Un'Goro Crater", "Silithus", "Burning Steppes", "Winterspring",
            "Western Plaguelands", "Eastern Plaguelands" } },                                 -- Thorium Ore
        [12365] = { "Mining", 245, { "Un'Goro Crater", "Silithus", "Burning Steppes", "Winterspring",
            "Western Plaguelands", "Eastern Plaguelands" } },                                 -- Dense Stone

        -- Herbalism
        [2447] = { "Herbalism", 1, { "Mulgore", "Tirisfal Glades", "Zephras Isle", "Teldrassil", "Durotar",
            "The Barrens", "Dun Morogh", "Elwynn Forest" } },                                 -- Peacebloom
        [765] = { "Herbalism", 1, { "Mulgore", "Tirisfal Glades", "Elwynn Forest", "Teldrassil", "Zephras Isle",
            "Dun Morogh", "The Barrens", "Durotar" } },                                       -- Silverleaf
        [2449] = { "Herbalism", 15, { "Mulgore", "The Barrens", "Tirisfal Glades", "Teldrassil", "Dun Morogh",
            "Elwynn Forest", "Durotar", "Zephras Isle" } },                                   -- Earthroot
        [785] = { "Herbalism", 50, { "The Barrens", "Silverpine Forest", "Loch Modan", "Westfall",
            "Redridge Mountains" } },                                                         -- Mageroyal
        [2452] = { "Herbalism", 50, { "The Barrens", "Silverpine Forest", "Loch Modan", "Westfall",
            "Redridge Mountains", "Duskwood" } },                                             -- Swiftthistle (Mageroyal, Briarthorn)
        [2450] = { "Herbalism", 70, { "The Barrens", "Duskwood", "Silverpine Forest", "Redridge Mountains",
            "Westfall" } },                                                                   -- Briarthorn
        [3820] = { "Herbalism", 85, { "Wetlands", "Stranglethorn Vale", "Ashenvale", "Desolace", "Westfall" } }, -- Stranglekelp
        [2453] = { "Herbalism", 100, { "Stonetalon Mountains", "The Barrens", "Ashenvale", "Duskwood",
            "Redridge Mountains" } },                                                         -- Bruiseweed
        [3355] = { "Herbalism", 115, { "Stranglethorn Vale", "Stonetalon Mountains", "Arathi Highlands",
            "Wetlands", "Thousand Needles" } },                                               -- Wild Steelbloom
        [3369] = { "Herbalism", 120, { "Desolace", "Duskwood" } },                            -- Grave Moss
        [3356] = { "Herbalism", 125, { "Stranglethorn Vale", "Wetlands", "Hillsbrad Foothills", "Ashenvale",
            "Stonetalon Mountains" } },                                                       -- Kingsblood
        [3357] = { "Herbalism", 150, { "Dustwallow Marsh", "Stranglethorn Vale", "Swamp of Sorrows", "Wetlands",
            "Alterac Mountains", "Desolace" } },                                              -- Liferoot
        [3818] = { "Herbalism", 160, { "Dustwallow Marsh", "Stranglethorn Vale", "Arathi Highlands",
            "Alterac Mountains", "Swamp of Sorrows" } },                                      -- Fadeleaf
        [3821] = { "Herbalism", 170, { "Stranglethorn Vale", "Feralas", "Arathi Highlands", "Dustwallow Marsh",
            "Swamp of Sorrows" } },                                                           -- Goldthorn
        [3358] = { "Herbalism", 185, { "Stranglethorn Vale", "Feralas", "Arathi Highlands", "Dustwallow Marsh",
            "Swamp of Sorrows" } },                                                           -- Khadgar's Whisker
        [3819] = { "Herbalism", 195, { "Alterac Mountains" } },                               -- Wintersbite
        [4625] = { "Herbalism", 205, { "Tanaris", "Searing Gorge", "Blasted Lands", "Badlands" } }, -- Firebloom
        [8831] = { "Herbalism", 210, { "Azshara", "The Hinterlands", "Feralas", "Tanaris", "Stranglethorn Vale" } }, -- Purple Lotus
        [8153] = { "Herbalism", 210, { "Azshara", "The Hinterlands", "Feralas", "Tanaris", "Stranglethorn Vale" } }, -- Wildvine (Purple Lotus)
        [8836] = { "Herbalism", 220, { "Eastern Plaguelands", "Western Plaguelands", "Felwood" } }, -- Arthas' Tears
        [8838] = { "Herbalism", 230, { "Feralas", "Azshara", "The Hinterlands", "Un'Goro Crater",
            "Western Plaguelands" } },                                                        -- Sungrass
        [8839] = { "Herbalism", 235, { "Swamp of Sorrows", "Un'Goro Crater" } },              -- Blindweed
        [8845] = { "Herbalism", 245, { "The Hinterlands" } },                                 -- Ghost Mushroom
        [8846] = { "Herbalism", 250, { "Felwood", "Blasted Lands", "Desolace" } },            -- Gromsblood
        [13464] = { "Herbalism", 260, { "Azshara", "Un'Goro Crater", "Eastern Plaguelands", "Felwood",
            "Burning Steppes" } },                                                            -- Golden Sansam
        [13463] = { "Herbalism", 270, { "Azshara", "Eastern Plaguelands", "Un'Goro Crater", "Felwood",
            "Burning Steppes", "Silithus", "Western Plaguelands" } },                         -- Dreamfoil
        [13465] = { "Herbalism", 280, { "Winterspring", "Eastern Plaguelands", "Azshara", "Un'Goro Crater",
            "Burning Steppes" } },                                                            -- Mountain Silversage
        [13466] = { "Herbalism", 285, { "Eastern Plaguelands", "Western Plaguelands", "Felwood" } }, -- Plaguebloom
        [13467] = { "Herbalism", 290, { "Winterspring" } },                                   -- Icecap
        [13468] = { "Herbalism", 300, { "Burning Steppes", "Silithus", "Winterspring", "Eastern Plaguelands" } }, -- Black Lotus

        -- Skinning: leather and hides by creature level (see the note above).
        [2934] = { "Skinning", nil, { "Elwynn Forest", "Teldrassil", "Zephras Isle" } },  -- Ruined Leather Scraps
        [2318] = { "Skinning", nil, { "Westfall", "The Barrens", "Darkshore", "Loch Modan" } }, -- Light Leather
        [783] = { "Skinning", nil, { "Westfall", "The Barrens", "Darkshore", "Loch Modan" } }, -- Light Hide
        [2319] = { "Skinning", nil, { "Wetlands", "Hillsbrad Foothills", "Ashenvale", "Thousand Needles" } }, -- Medium Leather
        [4232] = { "Skinning", nil, { "Wetlands", "Hillsbrad Foothills", "Ashenvale", "Thousand Needles" } }, -- Medium Hide
        [4234] = { "Skinning", nil, { "Stranglethorn Vale", "Badlands", "Swamp of Sorrows", "Dustwallow Marsh" } }, -- Heavy Leather
        [4235] = { "Skinning", nil, { "Stranglethorn Vale", "Badlands", "Swamp of Sorrows", "Dustwallow Marsh" } }, -- Heavy Hide
        [4304] = { "Skinning", nil, { "Tanaris", "Feralas", "The Hinterlands", "Blasted Lands" } }, -- Thick Leather
        [8169] = { "Skinning", nil, { "Tanaris", "Feralas", "The Hinterlands", "Blasted Lands" } }, -- Thick Hide
        [8170] = { "Skinning", nil, { "Winterspring", "Western Plaguelands", "Felwood", "Un'Goro Crater" } }, -- Rugged Leather
        [8171] = { "Skinning", nil, { "Winterspring", "Western Plaguelands", "Felwood", "Un'Goro Crater" } }, -- Rugged Hide
    },
}
