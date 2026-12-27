-- GoldAdvisor_Forever/Data/FarmSpots.lua
-- Where to farm cloth and leather and catch raw fish, for the profession guide. Hand-maintained from
-- WoW-Professions' WoW Forever farming guides (wow-professions.com/forever, read
-- 2026-12-21): zones, places, creatures and levels only, no guide text.
local ADDON_NAME, GAM = ...

GAM.FarmSpots = {
    -- spots[itemID] = { { zone, place or nil, some of its creatures or nil, lowest and highest
    -- creature level, faction to send there (nil: both) } }, the guides' favourites first.
    -- Horde can farm the Duskwood leather too, but the guide only advises it at high level.
    spots = {
        -- Wool Cloth
        [2592] = {
            { "The Barrens", "Bael Modan", "Bael'dun Excavator, Bael'dun Foreman", 21, 23 },
            { "Duskwood", "Tranquil Gardens Cemetery", "Skeletal Warrior, Skeletal Mage", 21, 23 },
            { "Hillsbrad Foothills", "Durnholde Keep", "Syndicate Watchman, Syndicate Rogue", 20, 22 },
            { "Hillsbrad Foothills", "Hillsbrad Fields", "Hillsbrad Farmer, Hillsbrad Farmhand", 22, 26, "Horde" },
            { "Wetlands", "river northeast of Dun Algaz", "Mosshide Gnoll, Mosshide Mongrel", 20, 22 },
            { "Stonetalon Mountains", "north of the Charred Vale", "Bloodfury Harpy, Bloodfury Ambusher", 23, 25 },
            { "Ashenvale", "Thistlefur Village", "Thistlefur Avenger, Thistlefur Shaman", 23, 24 },
            { "The Barrens", "hills northwest of the Crossroads", "Witchwing Slayer, Witchwing Windcaller", 16, 18 },
            { "Silverpine Forest", "Fenris Isle", "Rot Hide Brute, Rot Hide Plague Weaver", 16, 19 },
            { "Westfall", "south of Sentinel Hill", "Riverpaw Taskmaster, Riverpaw Bandit", 16, 19 },
            { "Westfall", "hills south of Moonbrook", "Defias Highwayman, Defias Knuckleduster", 16, 18 },
            { "Redridge Mountains", "north of Lakeshire", "Redridge Brute, Redridge Mystic", 17, 19 },
            { "Loch Modan", "Ironband's Excavation Site", "Stonesplinter Digger, Stonesplinter Geomancer", 17, 20 },
            { "Darkshore", "south of the Grove of the Ancients", "Blackwood Ursa, Blackwood Shaman", 18, 20 },
        },
        -- Silk Cloth
        [4306] = {
            { "Riverglades", "west part", "Redridge Scout, Redridge Trapper", 35, 38 },
            { "Stranglethorn Vale", "ruins northwest of Grom'gol", "Bloodscalp Scout, Bloodscalp Mystic", 34, 35 },
            { "Arathi Highlands", "Witherbark Village", "Witherbark Axe Thrower, Witherbark Witch Doctor", 32, 35 },
            { "Alterac Mountains", "north Ruins of Alterac", "Crushridge Ogre, Crushridge Brute", 34, 36 },
            { "Hillsbrad Foothills", "Nethander Stead", "Mudsnout Gnoll, Mudsnout Shaman", 26, 28 },
            { "Hillsbrad Foothills", "Azurelode Mine", "Hillsbrad Miner, Hillsbrad Foreman", 26, 28, "Horde" },
            { "Wetlands", "middle", "Dragonmaw Raider, Dragonmaw Swamprunner", 26, 28 },
            { "Thousand Needles", "north of Freewind Post", "Galak Scout, Galak Wrangler", 24, 26 },
        },
        -- Light Leather
        [2318] = {
            { "The Barrens", "raptor camp west of Northwatch Hold", "Sunscale Scytheclaw, Zhevra Charger", 16, 18 },
            { "The Barrens", "around Camp Taurajo", "Thunderhead, Zhevra Courser", 20, 22 },
            { "Darkshore", "south part", "Moonstalker Matriarch, Giant Foreststrider", 16, 20 },
            { "Ashenvale", nil, "Wild Buck, Ghostpaw Runner", 18, 20 },
            { "Loch Modan", nil, "Elder Mountain Boar, Black Bear Patriarch", 16, 17 },
            { "Silverpine Forest", "Moonrage cave", "Moonrage Darksoul, Moonrage Glutton", 12, 13 },
        },
        -- Medium Leather
        [2319] = {
            { "Duskwood", "Rotting Orchard and Roland's Doom", nil, 28, 31, "Alliance" },
            { "Ashenvale", "Terrowulf cave", "Terrowulf Fleshripper, Terrowulf Shadow Weaver", 28, 30 },
            { "Hillsbrad Foothills", "Foothill Caverns", "Cave Yeti, Ferocious Yeti", 30, 32 },
            { "Wetlands", "Whelgar's Excavation Site", "Mottled Scytheclaw, Mottled Razormaw", 25, 27 },
            { "Stonetalon Mountains", nil, "Pridewing Wyvern, Pridewing Skyhunter", 22, 24 },
            { "The Barrens", "south part", "Stormhide, Hecklefang Stalker", 22, 24 },
        },
        -- Heavy Leather
        [4234] = {
            { "Dustwallow Marsh", "Stonemaul Ruins", nil, 40, 44 },
            { "Stranglethorn Vale", nil, "Jungle Stalker, Young Jungle Stalker", 40, 41 },
            { "Feralas", "Feral Scar Vale yeti cave", "Feral Scar Yeti, Enraged Feral Scar", 43, 46 },
            { "Alterac Mountains", nil, "Mountain Yeti, Giant Yeti", 32, 34 },
        },
        -- Thick Leather
        [4304] = {
            { "Dustwallow Marsh", "Stonemaul Ruins and Den of Flame", nil, 40, 44 },
            { "Un'Goro Crater", "east part", "Ravasaur", 48, 51 },
            { "Searing Gorge", "cave", "Incendosaur", 47, 49 },
            { "Stranglethorn Vale", "basilisk cave", "Ironjaw Basilisk, Thrashtail Basilisk", 41, 44 },
        },
        -- Rugged Leather
        [8170] = {
            { "Winterspring", "south of Everlook", "Ice Thistle Yeti, Ice Thistle Patriarch", 55, 58 },
            { "Eastern Plaguelands", "near Plaguewood", "Frenzied Plaguehound, Monstrous Plaguebat", 56, 58 },
            { "Eastern Plaguelands", "north of the road to Darrowshire", "Plaguehound Runt, Plaguebat", 53, 55 },
            { "Un'Goro Crater", "west part", "Frenzied Pterrordax, Elder Diemetradon", 52, 55 },
            { "Felwood", "north part", "Felpaw Wolf, Angerclaw Bear", 47, 48 },
        },
    },
    -- fish[itemID] = { { zone, place, lowest and highest Fishing skill the guides fish there
    -- at, faction (nil: both) } }, the most of that fish first.
    fish = {
        -- Raw Brilliant Smallfish
        [6291] = {
            { "Mulgore", "Stonebull Lake", 1, 75, "Horde" },
            { "Tirisfal Glades", "Brightwater Lake", 1, 75, "Horde" },
            { "Elwynn Forest", "Crystal Lake", 1, 75, "Alliance" },
            { "Dun Morogh", "Iceflow Lake", 1, 75, "Alliance" },
            { "Teldrassil", "Lake Al'Ameth", 1, 75, "Alliance" },
            { "Zephras Isle", "any lake", 1, 75 },
        },
        -- Raw Longjaw Mud Snapper
        [6289] = {
            { "Stonetalon Mountains", "pond at Sun Rock Retreat", 130, 205, "Horde" },
            { "Ashenvale", "Mystral Lake", 130, 205 },
            { "Thunder Bluff, Undercity or Orgrimmar", "ponds and canals", 75, 130, "Horde" },
            { "Stormwind", "canals", 75, 130, "Alliance" },
            { "Mulgore", "Stonebull Lake", 1, 75, "Horde" },
            { "Elwynn Forest", "Crystal Lake", 1, 75, "Alliance" },
            { "Dun Morogh", "Iceflow Lake", 1, 75, "Alliance" },
        },
        -- Raw Slitherskin Mackerel
        [6303] = { { "Durotar", "coast south of Sen'jin Village", 1, 75, "Horde" } },
        -- Raw Bristle Whisker Catfish
        [6308] = {
            { "Stonetalon Mountains", "pond at Sun Rock Retreat", 130, 205, "Horde" },
            { "Ashenvale", "Mystral Lake", 130, 205 },
            { "Thunder Bluff, Undercity or Orgrimmar", "ponds and canals", 75, 130, "Horde" },
            { "Stormwind", "canals", 75, 130, "Alliance" },
        },
        -- Raw Mithril Head Trout
        [8365] = { { "Dustwallow Marsh", "inland water in the swamp", 205, 255 } },
        -- Raw Rockscale Cod
        [6362] = { { "Dustwallow Marsh", "ocean", 225, 255 } },
        -- Raw Redgill
        [13758] = { { "Feralas", "any lake or river except Jademir Lake", 255, 300 } },
    },
    -- Hides come from skinning the same creatures as the leather.
    hideOf = { [783] = 2318, [4232] = 2319, [4235] = 4234, [8169] = 4304, [8171] = 8170 },
    -- Cloth: the humanoid levels the guides' drop table rates best, and the chance there.
    clothLevels = {
        [2589] = { 11, 15, 33 },   -- Linen Cloth
        [2592] = { 21, 25, 24 },   -- Wool Cloth
        [4306] = { 31, 40, 29 },   -- Silk Cloth
        [4338] = { 41, 45, 24 },   -- Mageweave Cloth (the table ends at 45)
    },
}
