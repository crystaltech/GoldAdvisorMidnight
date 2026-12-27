-- GoldAdvisor_Forever/Core.lua
-- Namespace init, SavedVariables setup, event backbone, DB migration.
-- Module: GAM (root)

local ADDON_NAME, GAM = ...

-- Patch 12.1.5 removed the global GetItemInfo; C_Item.GetItemInfo replaces it.
local function GetItemInfo(item)
    local api = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    if api then return api(item) end
end
-- Own SavedVariables: Forever prices and plans never mix with Midnight data.
local DB_GLOBAL_NAME = "GoldAdvisorForeverDB"

-- ===== Namespace =====
GAM.version   = GAM.C.ADDON_VERSION
GAM.ahOpen    = false
GAM.realmKey  = nil   -- set on PLAYER_LOGIN

-- ===== Default DB schema =====
local DB_DEFAULTS = {
    addonVersion = GAM.C.ADDON_VERSION,
    strategySchemaVersion = GAM.C.STRATEGY_SCHEMA_VERSION,
    options = {
        ahCut        = GAM.C.AH_CUT,
        scanDelay    = GAM.C.DEFAULT_SCAN_DELAY,
        debugVerbosity = GAM.C.DEFAULT_VERBOSITY,
        minimapHidden  = false,
        minimapAngle   = 45,
        rankPolicy   = GAM.C.DEFAULT_RANK_POLICY,
        priceSource         = GAM.C.DEFAULT_PRICE_SOURCE,
        boltCostSource      = GAM.C.DEFAULT_BOLT_COST_SOURCE,
        ingotCostSource     = GAM.C.DEFAULT_INGOT_COST_SOURCE,
        -- Forever has no crafting stats, specialization nodes or Inscription,
        -- so there are no stat, node or pigment options.
        globalStartingCrafts = GAM.C.DEFAULT_STARTING_CRAFTS,
        shallowFillQty      = GAM.C.DEFAULT_FILL_QTY,
        goldReservePct      = GAM.C.DEFAULT_GOLD_RESERVE_PCT,
        uiScale             = GAM.C.DEFAULT_UI_SCALE,
        fadeWhileMoving     = true,    -- the main window is see-through while the character moves
        v2PricingMode        = GAM.C.DEFAULT_V2_PRICING_MODE,
        -- Manual input prices: off by default; kept for the session only unless saved.
        manualPricesEnabled = false,
        manualPricesKeep    = false,
        -- BoE gear strategies (sold one at a time): off by default.
        includeBoE          = false,
        gearOnly            = false,   -- the Strats list shows gear only (while it is included)
        -- Price scans skip strategies dimmed as uncraftable (not learned / no profession).
        scanSkipUncraftable = true,
        -- Per-session panel state
        compactMode         = false,   -- the window was last left narrow
        workspaceTab        = "today", -- the last tab open; new players start on Today
        itemTooltips        = true,    -- craft cost, profit and stock on item tooltips
        -- AH window behavior
        rememberAHWindowState = true,  -- reopen on AH open if the window was last left open
        lastAHWindowOpen    = true,    -- remembered main window state across AH sessions
    },
    patch      = {},
    priceCache = {},
    characterStock = {}, -- [GUID] = { name, faction, held, at } (OtherCharacters.lua)
    altMailItems = {},   -- [sender GUID][recipient GUID][itemID] = true (AltMail.lua)
    priceHistory = {},   -- [realmKey][itemID][day] = the day's average lowest price (PriceHistory.lua)
    scanState  = {},
    itemKeyDB  = {},   -- persisted full AH itemKeys discovered via browse fallback
    vendorPriceCache = {
        version = 1,
        characters = {},
    },
    v2StatCache = {
        version = 2,
        characters = {},
    },
    userStrats = {},   -- user-created strategies (same schema as GAM_STRATS_MANUAL entries)
    -- Account-wide appearance profiles. The selected profile is tracked per
    -- character so each toon can choose its own look from the shared list.
    activeThemeProfile = "Default",
    themeProfileSelections = {},
    themeProfiles = {},
}

-- ===== Migrations =====
-- Each entry: { dataVersion = N, migrate = function(db) ... end }
-- GoldAdvisorForeverDB starts at dataVersion 1; Midnight's upgrade steps
-- (dataVersion 2-22) never applied to it. Add Forever migrations here.
local MIGRATIONS = {
    -- Auction lengths were labelled 12/24/48 hours (Midnight's), but Forever's
    -- three choices are 2/8/24: same auctions, right hours.
    { dataVersion = 2, migrate = function(db)
        local HOURS = { [12] = 2, [24] = 8, [48] = 24 }
        local posting = db.options.posting
        if type(posting) == "table" then posting.duration = HOURS[posting.duration] end
        for _, character in pairs(db.craftHistory and db.craftHistory.characters or {}) do
            for _, event in ipairs(character.events or {}) do
                if event.kind == "post" then event.duration = HOURS[event.duration] end
            end
            -- Posts still to be confirmed are recorded later with the length kept here.
            for _, post in ipairs(character.waiting and character.waiting.posts or {}) do
                post.duration = HOURS[post.duration]
            end
        end
    end },
}

-- Each step works on a copy that replaces the data only when the whole step went
-- through: one that fails halfway would otherwise convert the same values again at
-- the next login.
local function RunMigrations(db)
    for _, m in ipairs(MIGRATIONS) do
        local current = tonumber(db.dataVersion) or 0
        if current < m.dataVersion then
            GAM.Log.Info("Migrating DB to dataVersion %d", m.dataVersion)
            local upgraded = CopyTable(db)
            local ok, err = pcall(m.migrate, upgraded)
            if not ok then
                GAM.Log.Warn("Migration %d failed: %s", m.dataVersion, tostring(err))
                return false, err
            else
                upgraded.dataVersion = m.dataVersion
                wipe(db)
                for key, value in pairs(upgraded) do db[key] = value end
            end
        end
    end
    return true
end

-- ===== Deep-merge defaults into target =====
local function ApplyDefaults(target, defaults)
    for k, v in pairs(defaults) do
        if target[k] == nil then
            if type(v) == "table" then
                target[k] = {}
                ApplyDefaults(target[k], v)
            else
                target[k] = v
            end
        elseif type(v) == "table" and type(target[k]) == "table" then
            ApplyDefaults(target[k], v)
        end
    end
end

-- ===== Patch scope helper =====
function GAM:GetPatchDB(patchTag)
    if self.State and self.State.GetPatchDB then
        return self.State.GetPatchDB(patchTag)
    end
    patchTag = patchTag or self.C.DEFAULT_PATCH
    local db  = self.db
    db.patch  = db.patch or {}
    if not db.patch[patchTag] then
        db.patch[patchTag] = {
            startingAmounts = {},
            favorites       = {},
            rankGroups      = {},
            priceOverrides    = {},
            inputQtyOverrides = {},
            craftsOverrides   = {},
            gearModes         = {},
        }
    end
    return db.patch[patchTag]
end

-- ===== Server identity =====
-- Since the 2026-11-20 hotfix Forever returns "" from GetRealmName and 0 from
-- GetRealmID (to stop layer-picking addons). The player GUID still carries the
-- server ID (Player-6925-01DA98E5): the same ID for every character on one
-- megaserver, whatever their home realm, so it identifies the megaserver.
-- Second value: false for a fallback that may change once the GUID is known.
function GAM:GetServerID()
    local guid = UnitGUID and UnitGUID("player")
    local serverID = guid and guid:match("^Player%-(%d+)%-")
    if serverID and serverID ~= "0" then return serverID, true end
    local realm = GetRealmName and GetRealmName()
    if realm and realm ~= "" then return realm, true end
    return "Forever", false
end

-- ===== Realm key =====
-- Forever: one price book per megaserver market (Alliance, Horde or the
-- cross-faction Neutral AH).
function GAM:GetMarketKey(market)
    local server = self:GetServerID()
    return server .. "-" .. market
end

-- The active market's key. GAM.Market resets the cached one on a switch.
function GAM:GetRealmKey()
    if self.realmKey then return self.realmKey end
    local _, known = self:GetServerID()
    local market = (self.Market and self.Market.GetActive()) or UnitFactionGroup("player") or "Neutral"
    local key = self:GetMarketKey(market)
    if known then self.realmKey = key end
    return key
end

-- ===== Price cache scoped to realm =====
function GAM:GetRealmCache()
    if self.State and self.State.GetRealmCache then
        return self.State.GetRealmCache()
    end
    local key = self:GetRealmKey()
    self.db.priceCache        = self.db.priceCache or {}
    self.db.priceCache[key]   = self.db.priceCache[key] or {}
    return self.db.priceCache[key]
end

-- ===== Event frame =====
local eventFrame = CreateFrame("Frame")
GAM._eventFrame  = eventFrame

local handlers = {}

function GAM:RegisterEvent(event, fn)
    handlers[event] = fn or handlers[event]
    eventFrame:RegisterEvent(event)
end

eventFrame:SetScript("OnEvent", function(_, event, ...)
    local h = handlers[event]
    if h then
        local ok, err = pcall(h, GAM, event, ...)
        if not ok then
            GAM.Log.Warn("Event %s error: %s", event, tostring(err))
        end
    end
end)

-- ===== ADDON_LOADED =====
handlers["ADDON_LOADED"] = function(self, _, name)
    if name ~= ADDON_NAME then return end

    -- Initialize only the containers migrations need. Full defaults must come
    -- afterward so they cannot mask legacy values a migration needs to inspect.
    _G[DB_GLOBAL_NAME] = _G[DB_GLOBAL_NAME] or {}
    self.db = _G[DB_GLOBAL_NAME]
    self.db.options = type(self.db.options) == "table" and self.db.options or {}

    -- Before the migrations: Init empties the log, which would lose their warnings.
    self.Log.Init(self.C.LOG_RING_SIZE, self.db.options.debugVerbosity)

    local migrationsOK = RunMigrations(self.db)
    if not migrationsOK then
        GAM.Log.Warn("Database migration stopped; defaults will fill only missing fields")
    end
    ApplyDefaults(self.db, DB_DEFAULTS)

    -- Update addonVersion in DB
    self.db.addonVersion = GAM.C.ADDON_VERSION

    local opts = self.db.options

    -- Init Importer (loads strat tables)
    self.Importer.Init()

    -- Init Minimap
    self.Minimap.Init()

    -- Init Settings (after Minimap so the button exists)
    if self.Settings then self.Settings.Init() end

    -- Apply saved scan delay so the first scan uses the user's preference,
    -- not the compiled constant (AHScan captures the constant at load time).
    if self.AHScan then
        self.AHScan.SetScanDelay(opts.scanDelay)
        -- Centralized scan progress callback: routed through GetActiveMainWindow so all
        -- progress events reach MainWindow without individual files registering separately.
        self.AHScan.SetProgressCallback(function(done, total, isComplete)
            local win = self:GetActiveMainWindow()
            if win and win.OnScanProgress then
                win.OnScanProgress(done, total, isComplete)
            end
        end)
    end

    self.Log.Info(self.L["LOADED_MSG"], GAM.C.ADDON_VERSION)

    -- Unregister — only fires once per addon
    eventFrame:UnregisterEvent("ADDON_LOADED")
end

-- ===== PLAYER_LOGIN =====
handlers["PLAYER_LOGIN"] = function(self)
    if self.Market then self.Market.Init() end
    self:GetRealmKey()
    self.Log.Debug("Realm key: %s", self.realmKey)
    if self.DataBroker and self.DataBroker.Init then
        self.DataBroker.Init()
    end
    if self.CooldownTracker and self.CooldownTracker.Init then
        self.CooldownTracker.Init()
    end

    if self.QuickBuy and self.QuickBuy.Init then
        self.QuickBuy.Init()
    end
    if self.CraftHistory and self.CraftHistory.Prune then GAM.Log.Try("History pruning", self.CraftHistory.Prune) end
    if self.Posting and self.Posting.Init then self.Posting.Init() end
    if self.PostingMail and self.PostingMail.Init then self.PostingMail.Init() end
    if self.HistoryCapture and self.HistoryCapture.Init then self.HistoryCapture.Init() end
    GAM.Log.Try("Other characters start-up", self.OtherCharacters.Init)
    GAM.Log.Try("Mail to your characters start-up", self.AltMail.Init)
    GAM.Log.Try("Item tooltip start-up", self.UI.ItemTooltip.Init)
    if self.CraftPlan and self.CraftPlan.Init then GAM.Log.Try("Craft Queue start-up", self.CraftPlan.Init) end
    -- Expired auctions and Auction House mail about to run out, on any character.
    if self.Stock and self.Stock.Reminders and C_Timer and C_Timer.After then
        C_Timer.After(8, function()
            local ok, lines = pcall(self.Stock.Reminders)
            for _, line in ipairs(ok and lines or {}) do print("|cffffd100[GAF]|r " .. line) end
        end)
    end
    -- Pre-warm WoW item cache for all strat itemIDs so crafting quality API
    -- calls (used by ARP Export) return correct data on first use.
    if self.Importer and self.Importer.GetAllStrats then
        local seen = {}
        for _, strat in ipairs(self.Importer.GetAllStrats()) do
            local function touch(item)
                if item and item.itemIDs then
                    for _, id in ipairs(item.itemIDs) do
                        if not seen[id] then
                            seen[id] = true
                            GetItemInfo(id)
                        end
                    end
                end
            end
            touch(strat.output)
            for _, o in ipairs(strat.outputs or {}) do touch(o) end
            for _, r in ipairs(strat.reagents or {}) do touch(r) end
            for _, variant in pairs(strat.rankVariants or {}) do
                touch(variant.output)
                for _, o in ipairs(variant.outputs or {}) do touch(o) end
                for _, r in ipairs(variant.reagents or {}) do touch(r) end
            end
        end
    end
end

-- ===== AH mini-button =====
-- Small circle button on AuctionHouseFrame. Shows only when auto-open is disabled.
-- Lazy-created on first AH open so AuctionHouseFrame is guaranteed to exist.
local ahBtn
local function GetOrCreateAHButton()
    if ahBtn then return ahBtn end
    ahBtn = CreateFrame("Button", GAM.RuntimeName("GAMAHButton"), AuctionHouseFrame)
    ahBtn:SetSize(26, 26)
    local closeBtn = AuctionHouseFrame.CloseButton or _G["AuctionHouseFrameCloseButton"]
    if closeBtn then
        ahBtn:SetPoint("RIGHT", closeBtn, "LEFT", -4, 0)
    else
        ahBtn:SetPoint("TOPRIGHT", AuctionHouseFrame, "TOPRIGHT", -30, -4)
    end
    ahBtn:SetFrameStrata("HIGH")
    ahBtn:SetFrameLevel(AuctionHouseFrame:GetFrameLevel() + 5)
    local bg = ahBtn:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    local icon = ahBtn:CreateTexture(nil, "ARTWORK")
    icon:SetSize(18, 18)
    icon:SetPoint("CENTER")
    icon:SetTexture("Interface\\Icons\\inv_misc_coin_01")
    local hl = ahBtn:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
    hl:SetAlpha(0.4)
    ahBtn:SetScript("OnClick", function()
        if GAM.UI and GAM.UI.MainWindow then GAM.UI.MainWindow.Toggle() end
    end)
    ahBtn:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_LEFT")
        GameTooltip:SetText(GAM.L["AH_BTN_TITLE"], 1, 0.82, 0, 1)
        GameTooltip:AddLine(GAM.L["AH_BTN_TIP"], 0.8, 0.8, 0.8, 1)
        GameTooltip:Show()
    end)
    ahBtn:SetScript("OnLeave", function() GameTooltip:Hide() end)
    ahBtn:Hide()
    return ahBtn
end

-- ===== AUCTION_HOUSE_SHOW =====
handlers["AUCTION_HOUSE_SHOW"] = function(self)
    self.ahOpen = true
    self.Log.Debug("AH opened.")
    -- Pick the faction or neutral price book before anything reads prices.
    if self.Market then self.Market.OnAuctionHouseShow() end
    local opts = self.db and self.db.options
    if self.UI and self.UI.MainWindow
            and (opts == nil or opts.rememberAHWindowState ~= false)
            and (opts == nil or opts.lastAHWindowOpen ~= false) then
        self.UI.MainWindow.Show()
    end
    GetOrCreateAHButton():Show()
    -- Pre-warm itemKey cache from persisted DB (skips slow browse on subsequent scans)
    if self.AHScan and self.AHScan.PreWarmCache then
        self.AHScan.PreWarmCache()
    end
    -- Resume scan if interrupted by AH close (flag set by AHScan.OnAHClosed).
    if self.AHScan and self.AHScan._pendingResume then
        self.AHScan.StartScan()
        self.AHScan._pendingResume = false
    end
end

-- ===== AUCTION_HOUSE_CLOSED =====
handlers["AUCTION_HOUSE_CLOSED"] = function(self)
    self.ahOpen = false
    self.Log.Debug("AH closed.")
    if self.QuickBuy and self.QuickBuy.Reset then
        self.QuickBuy.Reset()
    end
    if self.AHScan then
        self.AHScan.OnAHClosed()
    end
    if ahBtn then ahBtn:Hide() end
end

-- ===== COMMODITY_SEARCH_RESULTS_UPDATED =====
handlers["COMMODITY_SEARCH_RESULTS_UPDATED"] = function(self, _, itemID)
    if self.AHScan then
        self.AHScan.OnCommodityResults(itemID)
    end
end

handlers["COMMODITY_SEARCH_RESULTS_ADDED"] = handlers["COMMODITY_SEARCH_RESULTS_UPDATED"]

handlers["COMMODITY_SEARCH_RESULTS_RECEIVED"] = function(self)
    if self.AHScan and self.AHScan.OnCommodityResultsReceived then
        self.AHScan.OnCommodityResultsReceived()
    end
end

-- ===== ITEM_SEARCH_RESULTS_UPDATED =====
handlers["ITEM_SEARCH_RESULTS_UPDATED"] = function(self, _, itemKey)
    if self.AHScan then
        self.AHScan.OnItemResults(itemKey)
    end
end

handlers["ITEM_SEARCH_RESULTS_ADDED"] = handlers["ITEM_SEARCH_RESULTS_UPDATED"]

handlers["AUCTION_HOUSE_NEW_RESULTS_RECEIVED"] = function(self, _, itemKey)
    if self.AHScan and self.AHScan.OnNewResults then
        self.AHScan.OnNewResults(itemKey)
    end
end

handlers["AUCTION_HOUSE_THROTTLED_SYSTEM_READY"] = function(self)
    if self.AHScan and self.AHScan.OnThrottleReady then
        self.AHScan.OnThrottleReady()
    end
end

handlers["AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED"] = function(self)
    if self.AHScan and self.AHScan.OnThrottleMessageDropped then
        self.AHScan.OnThrottleMessageDropped()
    end
end

handlers["AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED"] = function(self)
    if self.AHScan and self.AHScan.OnThrottleResponseReceived then
        self.AHScan.OnThrottleResponseReceived()
    end
end

-- ===== AUCTION_HOUSE_BROWSE_RESULTS_UPDATED =====
-- Fires after SendBrowseQuery completes — used for name→itemID discovery.
handlers["AUCTION_HOUSE_BROWSE_RESULTS_UPDATED"] = function(self)
    if self.AHScan then
        self.AHScan.OnBrowseResults()
    end
end

handlers["COMMODITY_PRICE_UPDATED"] = function(self, _, unitPrice, totalPrice)
    if self.QuickBuy and self.QuickBuy.OnPriceUpdated then
        self.QuickBuy.OnPriceUpdated(unitPrice, totalPrice)
    end
end

handlers["COMMODITY_PRICE_UNAVAILABLE"] = function(self)
    if self.QuickBuy and self.QuickBuy.OnPriceUnavailable then
        self.QuickBuy.OnPriceUnavailable()
    end
end

-- Comes right before COMMODITY_PURCHASE_SUCCEEDED and, unlike it, names the purchase.
handlers["AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION"] = function(self, _, itemName, quantity)
    if self.HistoryCapture and self.QuickBuy then
        self.HistoryCapture.OnPurchaseNamed(itemName, quantity)
    end
end

handlers["COMMODITY_PURCHASE_SUCCEEDED"] = function(self)
    if self.HistoryCapture and self.HistoryCapture.IsAnswerLate() then return end
    if self.QuickBuy and self.QuickBuy.OnPurchaseSucceeded then
        self.QuickBuy.OnPurchaseSucceeded()
    end
end

handlers["COMMODITY_PURCHASE_FAILED"] = function(self)
    if self.QuickBuy and self.QuickBuy.OnPurchaseFailed then
        self.QuickBuy.OnPurchaseFailed()
    end
end

-- Register persistent events
GAM:RegisterEvent("ADDON_LOADED")
GAM:RegisterEvent("PLAYER_LOGIN")
GAM:RegisterEvent("AUCTION_HOUSE_SHOW")
GAM:RegisterEvent("AUCTION_HOUSE_CLOSED")
GAM:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
GAM:RegisterEvent("COMMODITY_SEARCH_RESULTS_ADDED")
GAM:RegisterEvent("COMMODITY_SEARCH_RESULTS_RECEIVED")
GAM:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
GAM:RegisterEvent("ITEM_SEARCH_RESULTS_ADDED")
GAM:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
GAM:RegisterEvent("AUCTION_HOUSE_NEW_RESULTS_RECEIVED")
GAM:RegisterEvent("AUCTION_HOUSE_THROTTLED_SYSTEM_READY")
GAM:RegisterEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
GAM:RegisterEvent("AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED")
GAM:RegisterEvent("COMMODITY_PRICE_UPDATED")
GAM:RegisterEvent("COMMODITY_PRICE_UNAVAILABLE")
GAM:RegisterEvent("AUCTION_HOUSE_SHOW_COMMODITY_WON_NOTIFICATION")
GAM:RegisterEvent("COMMODITY_PURCHASE_SUCCEEDED")
GAM:RegisterEvent("COMMODITY_PURCHASE_FAILED")

-- ===== Slash command =====
local slashKey = ADDON_NAME:upper():gsub("[^A-Z0-9]", "")
local primarySlash = GAM.C.PRIMARY_SLASH_COMMAND
_G["SLASH_" .. slashKey .. "1"] = primarySlash
_G["SLASH_" .. slashKey .. "2"] = "/goldadvisor"
SlashCmdList[slashKey] = function(input)
    local rawInput = input or ""
    local command, argument = rawInput:match("^%s*(%S*)%s*(.-)%s*$")
    local cmd = tostring(command or ""):lower()
    if cmd == "log" then
        if GAM.UI and GAM.UI.DebugLog then
            GAM.UI.DebugLog.Toggle()
        end
    elseif cmd == "settings" or cmd == "options" then
        if GAM.Settings then GAM.Settings.OpenPanel() end
    elseif cmd == "auditrecipes" then
        if GAM.RecipeAudit then GAM.RecipeAudit.Run(argument) end
    elseif cmd == "check" then
        if GAM.ForeverCheck then GAM.ForeverCheck.Run() end
    elseif cmd == "level" or cmd == "leveling" then
        local profession
        for _, name in ipairs(GAM.Leveling and GAM.Leveling.Professions() or {}) do
            if argument ~= "" and name:lower():find(argument:lower(), 1, true) == 1 then profession = name end
        end
        if GAM.UI and GAM.UI.LevelingWindow then GAM.UI.LevelingWindow.Show(profession) end
    elseif cmd == "help" then
        print("|cffff8800[GAF]|r " .. GAM.L["MSG_COMMAND_HELP"])
    elseif cmd == "globalstartqty" then
        if argument == "" then
            local qty = GAM.State and GAM.State.GetGlobalStartingCrafts
                and GAM.State.GetGlobalStartingCrafts()
                or GAM.C.DEFAULT_STARTING_CRAFTS
            print(string.format(
                "|cffff8800[GAF%s]|r Global starting crafts: %d. Usage: %s globalstartqty <quantity>",
                "", qty, primarySlash))
            return
        end

        local qty, err = GAM.State.SetGlobalStartingCrafts(argument)
        if not qty then
            print("|cffff8800[GAF]|r " .. tostring(err))
            return
        end
        if GAM.UI and GAM.UI.MainWindow and GAM.UI.MainWindow.Refresh then
            GAM.UI.MainWindow.Refresh()
        end
        if GAM.Settings and GAM.Settings.Refresh then
            GAM.Settings.Refresh()
        end
        print(string.format(
            "|cffff8800[GAF]|r Global starting crafts set to %d. Per-strategy values are unchanged.",
            qty))
    elseif cmd == "" then
        if GAM.UI and GAM.UI.MainWindow then
            GAM.UI.MainWindow.Toggle()
        end
    else
        print("|cffff8800[GAF]|r " .. GAM.L["MSG_UNKNOWN_COMMAND"])
    end
end

-- ===== UI namespace =====
GAM.UI = GAM.UI or {}

function GAM:GetActiveMainWindow()
    return self.UI.MainWindow
end
