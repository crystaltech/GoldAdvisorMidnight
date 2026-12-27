-- GoldAdvisor_Forever/Constants.lua
-- Central configuration. All tunable values live here.
-- Module: GAM.C

local ADDON_NAME, GAM = ...
-- WoW: Forever professions with sellable stackable crafts. Forever has no
-- crafting stats, so no profession owns a formula profile.
local PROFESSION_REGISTRY = {
    { name = "Alchemy",        enumName = "Alchemy",        skillLineID = 171, profKey = "alch", profiles = {}, aliases = { "alchemy", "alch" } },
    { name = "Blacksmithing",  enumName = "Blacksmithing",  skillLineID = 164, profKey = "bs",   profiles = {}, aliases = { "blacksmith", "bs" } },
    { name = "Cooking",        enumName = "Cooking",        skillLineID = 185, profKey = "cook", profiles = {}, aliases = { "cooking", "cook" } },
    { name = "Enchanting",     enumName = "Enchanting",     skillLineID = 333, profKey = "ench", profiles = {}, aliases = { "enchant", "ench" } },
    { name = "Engineering",    enumName = "Engineering",    skillLineID = 202, profKey = "eng",  profiles = {}, aliases = { "engineer", "eng" } },
    { name = "First Aid",      enumName = "FirstAid",       skillLineID = 129, profKey = "fa",   profiles = {}, aliases = { "firstaid", "fa" } },
    { name = "Leatherworking", enumName = "Leatherworking", skillLineID = 165, profKey = "lw",   profiles = {}, aliases = { "leather", "lw" } },
    { name = "Mining",         enumName = "Mining",         skillLineID = 186, profKey = "mine", profiles = {}, aliases = { "mining", "smelt" } },
    { name = "Tailoring",      enumName = "Tailoring",      skillLineID = 197, profKey = "tail", profiles = {}, aliases = { "tailor", "tail" } },
}

local SUPPORTED_PROFESSIONS = {}
local PROFESSION_SKILL_LINES = {}
for _, profession in ipairs(PROFESSION_REGISTRY) do
    SUPPORTED_PROFESSIONS[#SUPPORTED_PROFESSIONS + 1] = profession.name
    PROFESSION_SKILL_LINES[profession.name] = profession.skillLineID
end

GAM.C = {
    ADDON_ID             = ADDON_NAME,
    -- Release UI selection is independent of the addon folder/name.
    USE_COMFORTABLE_UI   = true,
    ADDON_DISPLAY_NAME   = "Gold Advisor Forever",
    PRIMARY_SLASH_COMMAND = "/gaf",
    -- Locale/*.lua catalogs stay in the addon for future human review, but every
    -- client shows the English base strings until this is switched back on.
    TRANSLATIONS_ENABLED = false,
    ADDON_VERSION       = "0.2.1-beta",
    DATA_VERSION         = 1,
    STRATEGY_SCHEMA_VERSION = 1,
    DEFAULT_PATCH        = "forever-1",

    PROFESSION_REGISTRY = PROFESSION_REGISTRY,
    SUPPORTED_PROFESSIONS = SUPPORTED_PROFESSIONS,
    PROFESSION_SKILL_LINES = PROFESSION_SKILL_LINES,

    -- Legacy spreadsheet compatibility only. Exhaust Materials reads the
    -- CraftSim-derived constants owned by PricingFormula/CraftingStats.
    BASE_MCM             = 1.25,
    BASE_RS              = 0.30,

    -- Economy
    AH_CUT               = 0.05,   -- faction AH fee (also used as the DB default)
    -- Forever megaservers have a faction AH per side plus a cross-faction
    -- neutral AH (Booty Bay, Gadgetzan, Everlook) with a higher cut.
    -- Fan-guide values; confirm from sale mail (FOREVER-PORT-PLAN open checks).
    AH_CUT_BY_MARKET     = { Alliance = 0.05, Horde = 0.05, Neutral = 0.15 },

    -- AH scanning throttle (seconds)
    SCAN_DELAY           = 1.0,    -- between successive queries
    RESULT_WAIT          = 10.0,   -- timeout waiting for results
    RESULT_RETRY_DELAY   = 0.5,    -- between retry attempts
    MAX_RETRY            = 5,
    EVENT_PROCESS_DELAY  = 0.8,    -- wait after event before reading results
    AH_POLL_INTERVAL     = 0.35,   -- cache polling when Blizzard omits a result event
    AH_PAGE_WAIT         = 3.0,    -- wait for a requested extra page of results
    AH_ITEM_LOAD_WAIT    = 3.0,    -- longest wait for an item's data before searching it anyway
    AH_ITEM_LOAD_AHEAD   = 10,     -- queued items whose data is asked for early
    AH_MAX_MORE_REQUESTS = 5,      -- bounded result-depth pagination per query
    SCAN_UI_REFRESH_INTERVAL = 5.0, -- while scanning, reprice changed visible rows at most this often

    -- Pricing
    PRICE_STALE_SECONDS  = 600,    -- 10-minute cache freshness

    -- Debug log
    LOG_RING_SIZE        = 2000,

    -- Default options (mirrors DB.options defaults)
    DEFAULT_SCAN_DELAY   = 1.0,
    DEFAULT_VERBOSITY    = 1,      -- 0=off,1=info,2=debug,3=verbose
    DEFAULT_RANK_POLICY  = "lowest",
    DEFAULT_PRICE_SOURCE         = "ah",
    DEFAULT_BOLT_COST_SOURCE     = "ah",  -- "ah" | "craft"
    DEFAULT_INGOT_COST_SOURCE    = "ah",  -- "ah" | "craft"
    DEFAULT_V2_PRICING_MODE      = "exhaust_materials",

    -- Default batch size used when a strategy has no saved per-strategy override.
    DEFAULT_STARTING_CRAFTS = 50,
    MIN_STARTING_CRAFTS     = 1,
    MAX_STARTING_CRAFTS     = 1000000,

    -- UI scale
    DEFAULT_UI_SCALE     = 1.0,    -- frame scale applied to non-settings addon windows/popups
    MIN_UI_SCALE         = 0.7,
    MAX_UI_SCALE         = 1.5,

    -- Fill-price simulation quantities
    DEFAULT_FILL_QTY = 50,     -- legacy saved option default; pricing no longer reads it

    -- Share of the player's gold the Shopping budget check keeps unspent
    DEFAULT_GOLD_RESERVE_PCT = 20,
    MIN_GOLD_RESERVE_PCT     = 0,
    MAX_GOLD_RESERVE_PCT     = 90,

    -- Market pricing (errs toward higher costs and lower sale prices).
    -- Bait: listings below the lower quartile fence (Q1 - 1.5 x IQR) of the
    -- first max(needed, MARKET_SAMPLE_UNITS) units are ignored when buying.
    -- Expensive units inside the needed quantity are kept: they would be paid.
    -- A short market prices the missing units at the highest listed price.
    MARKET_SAMPLE_UNITS      = 50,     -- bait-detection window and saved reference price depth
    MARKET_FENCE_MIN_UNITS   = 8,      -- fewer units: too little data to call anything bait
    SCAN_DEPTH_UNITS         = 25000,  -- scans page deeper until this many units are listed
    -- Saved per item after a scan, so needed-quantity pricing survives /reload.
    DEPTH_CURVE_POINTS       = { 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 10000, 25000 },

    -- ── New UI (MainWindow) layout constants ────────────────────────────
    LEFT_PANEL_W            = 190,   -- left panel (tools/scan)
    HEADER_H                = 34,    -- title bar height
    STATUS_BAR_H            = 22,    -- bottom status bar height
    TICKER_H                = 18,    -- community info scrolling ticker height

    -- Best Strategy scoring thresholds

    -- Vendor-purchasable items: static lowest-listing buy prices in copper.
    -- A faction-linked merchant can quote a higher price when the character
    -- lacks its reputation discount. Checked after manual overrides, before AH.
    -- Vendor trade goods: Data/VendorPricesGenerated.lua (Forever BuyPrice).
    VENDOR_PRICES = GAM.ForeverVendorPrices or {},
}

-- Vertical integration is on when any intermediate (pigments, ingots, bolts)
-- is costed from the player's own crafting instead of the Auction House.
-- The one rule for pricing and UI alike.
function GAM.IsVerticalIntegrationEnabled(opts)
    return opts.pigmentCostSource == "mill" or opts.ingotCostSource == "craft" or opts.boltCostSource == "craft"
end

function GAM.SetVerticalIntegration(opts, enabled)
    opts.pigmentCostSource = enabled and "mill" or "ah"
    opts.boltCostSource = enabled and "craft" or "ah"
    opts.ingotCostSource = enabled and "craft" or "ah"
end

-- Preserve the established production frame and broker names.
function GAM.RuntimeName(stableName)
    return stableName
end
