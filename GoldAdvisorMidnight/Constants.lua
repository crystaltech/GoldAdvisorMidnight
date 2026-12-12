-- GoldAdvisorMidnight/Constants.lua
-- Central configuration. All tunable values live here.
-- Module: GAM.C

local ADDON_NAME, GAM = ...
local workbookProfiles = (GAM.WorkbookGenerated and GAM.WorkbookGenerated.formulaProfiles) or {}

local function ProfileDefault(profileKey, field, fallback)
    local profile = workbookProfiles[profileKey]
    local value = profile and profile[field]
    if value == nil then
        return fallback
    end
    return value
end

-- Shared profession registry for importing, native stat capture, CraftSim, and UI.
-- Keep profile ownership here so integrations cannot silently omit a profession.
local PROFESSION_REGISTRY = {
    { name = "Alchemy",        enumName = "Alchemy",        skillLineID = 171, profKey = "alch", profiles = { "alchemy" }, aliases = { "alchemy", "alch" } },
    { name = "Blacksmithing",  enumName = "Blacksmithing",  skillLineID = 164, profKey = "bs",   profiles = { "blacksmithing" }, aliases = { "blacksmith", "bs" } },
    { name = "Cooking",        enumName = "Cooking",        skillLineID = 185, profKey = "cook", profiles = { "cooking", "cook_salvage" }, aliases = { "cooking", "cook" } },
    { name = "Enchanting",     enumName = "Enchanting",     skillLineID = 333, profKey = "ench", profiles = { "ench_shatter", "ench_craft" }, aliases = { "enchant", "ench" } },
    { name = "Engineering",    enumName = "Engineering",    skillLineID = 202, profKey = "eng",  profiles = { "engineering_recycling", "engineering_craft" }, aliases = { "engineer", "eng" } },
    { name = "Inscription",    enumName = "Inscription",    skillLineID = 773, profKey = "insc", profiles = { "insc_milling", "insc_ink", "insc_missive_estimated", "insc_codified" }, aliases = { "inscription", "insc" } },
    { name = "Jewelcrafting",  enumName = "Jewelcrafting",  skillLineID = 755, profKey = "jc",   profiles = { "jc_prospect", "jc_crush", "jc_refine", "jc_craft" }, aliases = { "jewelcraft", "jc" } },
    { name = "Leatherworking", enumName = "Leatherworking", skillLineID = 165, profKey = "lw",   profiles = { "leatherworking" }, aliases = { "leather", "lw" } },
    { name = "Tailoring",      enumName = "Tailoring",      skillLineID = 197, profKey = "tail", profiles = { "tailoring" }, aliases = { "tailor", "tail" } },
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
    ADDON_DISPLAY_NAME   = "Gold Advisor Midnight",
    PRIMARY_SLASH_COMMAND = "/gam",
    -- Locale/*.lua catalogs stay in the addon for future human review, but every
    -- client shows the English base strings until this is switched back on.
    TRANSLATIONS_ENABLED = false,
    ADDON_VERSION       = "2.3.11",
    DATA_VERSION         = 22,
    STRATEGY_SCHEMA_VERSION = 1,
    DEFAULT_PATCH        = "midnight-1",

    PROFESSION_REGISTRY = PROFESSION_REGISTRY,
    SUPPORTED_PROFESSIONS = SUPPORTED_PROFESSIONS,
    PROFESSION_SKILL_LINES = PROFESSION_SKILL_LINES,

    -- Legacy spreadsheet compatibility only. Exhaust Materials reads the
    -- CraftSim-derived constants owned by PricingFormula/CraftingStats.
    BASE_MCM             = 1.25,
    BASE_RS              = 0.30,

    -- Economy
    AH_CUT               = 0.05,   -- 5% AH fee (also used as the DB default)

    -- AH scanning throttle (seconds)
    SCAN_DELAY           = 1.0,    -- between successive queries
    RESULT_WAIT          = 10.0,   -- timeout waiting for results
    RESULT_RETRY_DELAY   = 0.5,    -- between retry attempts
    MAX_RETRY            = 5,
    EVENT_PROCESS_DELAY  = 0.8,    -- wait after event before reading results
    AH_POLL_INTERVAL     = 0.35,   -- cache polling when Blizzard omits a result event
    AH_PAGE_WAIT         = 3.0,    -- wait for a requested extra page of results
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
    DEFAULT_PIGMENT_COST_SOURCE  = "ah",  -- "ah" | "mill"
    DEFAULT_BOLT_COST_SOURCE     = "ah",  -- "ah" | "craft"
    DEFAULT_INGOT_COST_SOURCE    = "ah",  -- "ah" | "craft"
    DEFAULT_V2_PRICING_MODE      = "exhaust_materials",

    -- Default batch size used when a strategy has no saved per-strategy override.
    DEFAULT_STARTING_CRAFTS = 50,
    MIN_STARTING_CRAFTS     = 1,
    MAX_STARTING_CRAFTS     = 1000000,

    -- Crafting stat defaults (percent values; decimals allowed; match workbook baseline values)
    -- Milling, Prospecting, Crushing, Shattering: no Multicraft stat (profession window doesn't show it).
    -- Inscription
    DEFAULT_INSC_MILLING_RES   = ProfileDefault("insc_milling", "defaultRes", 30.1),
    DEFAULT_INSC_INK_MULTI     = ProfileDefault("insc_ink", "defaultMulti", 29.7),
    DEFAULT_INSC_INK_RES       = ProfileDefault("insc_ink", "defaultRes", 16.1),
    -- Jewelcrafting
    DEFAULT_JC_PROSPECT_RES    = ProfileDefault("jc_prospect", "defaultRes", 33),
    DEFAULT_JC_CRUSH_RES       = ProfileDefault("jc_crush", "defaultRes", 33.0),
    DEFAULT_JC_CRAFT_MULTI     = ProfileDefault("jc_craft", "defaultMulti", 29.5),
    DEFAULT_JC_CRAFT_RES       = ProfileDefault("jc_craft", "defaultRes", 33.0),
    -- Enchanting
    DEFAULT_ENCH_SHATTER_RES   = ProfileDefault("ench_shatter", "defaultRes", 7.8),
    DEFAULT_ENCH_CRAFT_MULTI   = ProfileDefault("ench_craft", "defaultMulti", 24.5),
    DEFAULT_ENCH_CRAFT_RES     = ProfileDefault("ench_craft", "defaultRes", 16),
    -- Alchemy
    DEFAULT_ALCH_MULTI         = ProfileDefault("alchemy", "defaultMulti", 30),
    DEFAULT_ALCH_RES           = ProfileDefault("alchemy", "defaultRes", 15),
    -- Cooking
    DEFAULT_COOK_MULTI         = ProfileDefault("cooking", "defaultMulti", 2.7),
    DEFAULT_COOK_RES           = ProfileDefault("cooking", "defaultRes", 8.8),
    -- Tailoring
    DEFAULT_TAIL_MULTI         = ProfileDefault("tailoring", "defaultMulti", 21.4),
    DEFAULT_TAIL_RES           = ProfileDefault("tailoring", "defaultRes", 12.1),
    -- Blacksmithing
    DEFAULT_BS_MULTI           = ProfileDefault("blacksmithing", "defaultMulti", 27.9),
    DEFAULT_BS_RES             = ProfileDefault("blacksmithing", "defaultRes", 18.7),
    -- Leatherworking
    DEFAULT_LW_MULTI           = ProfileDefault("leatherworking", "defaultMulti", 32.0),
    DEFAULT_LW_RES             = ProfileDefault("leatherworking", "defaultRes", 14.9),
    -- Engineering (split: recycling has no multi; crafting has separate multi/res)
    DEFAULT_ENG_RECYCLE_RES    = ProfileDefault("engineering_recycling", "defaultRes", 36.0),
    DEFAULT_ENG_CRAFT_MULTI    = ProfileDefault("engineering_craft", "defaultMulti", 31.1),
    DEFAULT_ENG_CRAFT_RES      = ProfileDefault("engineering_craft", "defaultRes", 20.4),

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
    MAIN_WIN_W              = 1080,  -- total frame width
    MAIN_WIN_H              = 680,   -- total frame height (increased to fit profession dropdown + ticker)
    LEFT_PANEL_W            = 190,   -- left panel (tools/scan)
    RIGHT_PANEL_W           = 420,   -- right panel (inline detail); center = remainder
    HEADER_H                = 34,    -- title bar height
    STATUS_BAR_H            = 22,    -- bottom status bar height
    TICKER_H                = 18,    -- community info scrolling ticker height

    -- Best Strategy scoring thresholds

    -- Vendor-purchasable items: static lowest-listing buy prices in copper.
    -- A faction-linked merchant can quote a higher price when the character
    -- lacks its reputation discount. Checked after manual overrides, before AH.
    VENDOR_PRICES = {
        [240991] = 27500,  -- Sunglass Vial R1      (2g 75s); R2 (240990) is crafted-only
        [245881] = 2105,   -- Lexicologist's Vellum (21s 5c)
        [245882] = 3595,   -- Thalassian Songwater  (35s 95c)
        [243060] = 3000,   -- Luminant Flux         (30s)
        [251665] = 700,    -- Silverleaf Thread     (7s)
        [251691] = 700,    -- Embroidery Floss      (7s)
        [253302] = 2105,   -- Malleable Wireframe   (21s 5c)
        [253303] = 2105,   -- Pile of Junk          (21s 5c)
        [242643] = 860,    -- A Big Ol' Stick of Butter (8s 60c)
        [242641] = 1010,   -- Cooking Spirits          (10s 10c)
        [242644] = 770,    -- Mana-Wyrm Essence        (7s 70c)
        [242645] = 1125,   -- Ripened Vegetable Assortment (11s 25c)
        [242646] = 1075,   -- Pouch of Spices          (10s 75c)
        [242647] = 1000,   -- Tavern Fixings           (10s)
        [242642] = 1225,   -- Thalassian Herbs         (12s 25c)
    },
}

-- Vertical integration is on when any intermediate (pigments, ingots, bolts)
-- is costed from the player's own crafting instead of the Auction House.
-- The one rule for pricing and UI alike.
function GAM.IsVerticalIntegrationEnabled(opts)
    return opts.pigmentCostSource == "mill" or opts.ingotCostSource == "craft" or opts.boltCostSource == "craft"
end

-- Preserve the established production frame and broker names.
function GAM.RuntimeName(stableName)
    return stableName
end
