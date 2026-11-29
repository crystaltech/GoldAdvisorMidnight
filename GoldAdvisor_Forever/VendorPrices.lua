-- GoldAdvisor_Forever/VendorPrices.lua
-- Character-specific merchant price capture with static catalog fallback.
-- Module: GAM.VendorPrices

local ADDON_NAME, GAM = ...
local VendorPrices = {}
GAM.VendorPrices = VendorPrices

local CACHE_VERSION = 1

local function GetTimestamp()
    if type(time) == "function" then
        return time()
    end
    return 0
end

local function GetCharacterKey()
    local name, realm
    if type(UnitFullName) == "function" then
        name, realm = UnitFullName("player")
    end
    if not name and type(UnitName) == "function" then
        name = UnitName("player")
    end
    if not realm and type(GetRealmName) == "function" then
        realm = GetRealmName()
    end
    return tostring(name or "Unknown") .. "-" .. tostring(realm or "Unknown")
end

local function EnsureCharacterCache()
    local db = GAM.db or _G[ADDON_NAME .. "DB"]
    if type(db) ~= "table" then
        return nil
    end

    db.vendorPriceCache = type(db.vendorPriceCache) == "table" and db.vendorPriceCache or {}
    local cache = db.vendorPriceCache
    cache.version = CACHE_VERSION
    cache.characters = type(cache.characters) == "table" and cache.characters or {}

    local characterKey = GetCharacterKey()
    cache.characters[characterKey] = type(cache.characters[characterKey]) == "table"
        and cache.characters[characterKey] or {}
    local character = cache.characters[characterKey]
    character.prices = type(character.prices) == "table" and character.prices or {}
    return character, cache, characterKey
end

local function GetMerchantItemPrice(index)
    if C_MerchantFrame and type(C_MerchantFrame.GetItemInfo) == "function" then
        local info = C_MerchantFrame.GetItemInfo(index)
        if type(info) == "table" then
            return tonumber(info.price), tonumber(info.stackCount), info.hasExtendedCost and true or false
        end
    end

    if type(GetMerchantItemInfo) == "function" then
        local _, _, price, quantity, _, _, _, hasExtendedCost = GetMerchantItemInfo(index)
        return tonumber(price), tonumber(quantity), hasExtendedCost and true or false
    end
    return nil, nil, false
end

local function GetMerchantItemIDSafe(index)
    if type(GetMerchantItemID) == "function" then
        local itemID = tonumber(GetMerchantItemID(index))
        if itemID then
            return itemID
        end
    end
    if type(GetMerchantItemLink) == "function" then
        local link = GetMerchantItemLink(index)
        return tonumber(type(link) == "string" and link:match("item:(%d+)") or nil)
    end
    return nil
end

local function NotifyPriceChange(changedCount)
    if changedCount <= 0 then
        return
    end
    if GAM.Log and GAM.Log.Info then
        GAM.Log.Info("Captured %d updated live vendor price(s)", changedCount)
    end
    local mainWindow = GAM.UI and GAM.UI.MainWindow
    if mainWindow and mainWindow.Refresh then
        mainWindow.Refresh()
    end
end

-- Forever: a price seen at any vendor with unlimited stock (WorldCapture,
-- account-wide), e.g. the Black Market reagent caps or new vendor goods.
local function SeenPrice(itemID)
    local capture = GAM.WorldCapture
    local price = capture and capture.VendorPrice and capture.VendorPrice(tonumber(itemID))
    return price and price > 0 and price or nil
end

function VendorPrices.IsVendorItem(itemID)
    if itemID == nil then return false end
    if GAM.C and type(GAM.C.VENDOR_PRICES) == "table" and GAM.C.VENDOR_PRICES[itemID] ~= nil then
        return true
    end
    return SeenPrice(itemID) ~= nil
end

function VendorPrices.GetLivePrice(itemID)
    itemID = tonumber(itemID)
    if not itemID then
        return nil
    end
    local character = EnsureCharacterCache()
    local entry = character and character.prices[itemID] or nil
    local price = entry and tonumber(entry.price) or nil
    if price and price > 0 then
        return price, entry
    end
    return nil
end

function VendorPrices.GetPrice(itemID)
    local livePrice, entry = VendorPrices.GetLivePrice(itemID)
    if livePrice then
        return livePrice, "live", entry
    end
    -- Seen in game beats the client-data estimate.
    local seenPrice = SeenPrice(itemID)
    if seenPrice then
        return seenPrice, "seen"
    end
    local staticPrice = GAM.C and GAM.C.VENDOR_PRICES and GAM.C.VENDOR_PRICES[itemID] or nil
    if staticPrice ~= nil then
        return staticPrice, "static"
    end
    return nil
end

function VendorPrices.GetResolvedCatalog()
    local resolved = {}
    for itemID, price in pairs((GAM.C and GAM.C.VENDOR_PRICES) or {}) do
        resolved[itemID] = VendorPrices.GetLivePrice(itemID) or SeenPrice(itemID) or price
    end
    local data = GAM.db and GAM.db.worldData
    for itemID in pairs(data and data.vendorItems or {}) do
        if not resolved[itemID] then resolved[itemID] = VendorPrices.GetLivePrice(itemID) or SeenPrice(itemID) end
    end
    return resolved
end

-- Always resolve the current merchant slot; cached prices cannot identify stock.
local merchantOpen
function VendorPrices.GetMerchantOffer(itemID)
    -- Merchant addons may hide Blizzard's frame while the merchant is open.
    local open = merchantOpen
    if open == nil then open = MerchantFrame and MerchantFrame:IsShown() end
    if not open or type(GetMerchantNumItems) ~= "function" then return nil end
    for index = 1, (GetMerchantNumItems() or 0) do
        if GetMerchantItemIDSafe(index) == tonumber(itemID) then
            local price, bundle, extended = GetMerchantItemPrice(index)
            local available, purchasable
            if C_MerchantFrame and C_MerchantFrame.GetItemInfo then
                local info = C_MerchantFrame.GetItemInfo(index)
                available, purchasable = info and info.numAvailable, info and info.isPurchasable
            elseif GetMerchantItemInfo then
                local _, _, _, _, stock, canBuy = GetMerchantItemInfo(index)
                available, purchasable = stock, canBuy
            end
            if price and price >= 0 and bundle and bundle > 0 and not extended
                and purchasable ~= false and available ~= 0 then
                return {
                    index = index, unitPrice = price / bundle, bundle = bundle,
                    available = tonumber(available) or -1,
                    maxStack = GetMerchantItemMaxStack(index) or bundle,
                }
            end
        end
    end
end

-- Compare actual purchase sources, excluding manual and CraftSim valuations.
function VendorPrices.ResolvePurchase(itemID, quantity, quotedTotal, offer)
    local vendor, basis, observation = VendorPrices.GetPrice(itemID)
    if offer then vendor, basis, observation = offer.unitPrice, "live", {stackCount = offer.bundle} end
    quantity = math.max(1, math.ceil(tonumber(quantity) or 1))
    local bundle = math.max(1, tonumber(observation and observation.stackCount) or 1)
    local vendorTotal = vendor and math.ceil(quantity / bundle) * bundle * vendor
    local auction, stale
    if quotedTotal then
        auction = tonumber(quotedTotal) / quantity
    elseif GAM.AHScan and GAM.AHScan.GetRawScanSnapshot then
        local snapshot = GAM.AHScan.GetRawScanSnapshot(itemID)
        if snapshot then
            stale = not snapshot.ts or (GetTimestamp() - snapshot.ts) > (GAM.C.PRICE_STALE_SECONDS or 600)
            -- Compare the full fill cost, without the pricing model's outlier trim.
            local remaining, total = quantity, 0
            for _, row in ipairs(snapshot.prices or {}) do
                local take = math.min(remaining, math.max(0, tonumber(row.quantity) or 0))
                if tonumber(row.unitPrice) and row.unitPrice > 0 then
                    total = total + take * row.unitPrice
                    remaining = remaining - take
                end
                if remaining <= 0 then break end
            end
            if remaining > 0 then return vendor and "vendor" or "auction", vendor, basis end
            auction = total / quantity
        end
    end
    if not auction and not quotedTotal and quantity == 1 and GAM.Pricing and GAM.Pricing.GetUnitPrice then
        auction, stale = GAM.Pricing.GetUnitPrice(itemID, quantity <= 1)
    end
    if auction and auction > 0 and not stale and (not vendorTotal or auction * quantity < vendorTotal) then
        return "auction", auction, basis
    end
    return vendor and "vendor" or "auction", vendor, basis
end

-- A live merchant offer may differ from the cached vendor price. Compare its
-- complete bundle cost against the same fresh AH baseline used by shopping.
function VendorPrices.ShouldBuyAtMerchant(itemID, quantity, offer)
    if not offer then return false end
    return VendorPrices.ResolvePurchase(itemID, quantity, nil, offer) == "vendor"
end

function VendorPrices.CaptureMerchant()
    if type(GetMerchantNumItems) ~= "function" then
        return 0, 0
    end
    local character, cache = EnsureCharacterCache()
    if not character then
        return 0, 0
    end

    local capturedCount, changedCount = 0, 0
    local observedAt = GetTimestamp()
    local itemCount = math.max(0, tonumber(GetMerchantNumItems()) or 0)
    for index = 1, itemCount do
        local itemID = GetMerchantItemIDSafe(index)
        if VendorPrices.IsVendorItem(itemID) then
            local totalPrice, stackCount, hasExtendedCost = GetMerchantItemPrice(index)
            stackCount = math.max(1, tonumber(stackCount) or 1)
            if totalPrice and totalPrice > 0 and not hasExtendedCost then
                local unitPrice = totalPrice / stackCount
                local previous = character.prices[itemID]
                if not previous or tonumber(previous.price) ~= unitPrice then
                    changedCount = changedCount + 1
                    if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision() end
                end
                character.prices[itemID] = {
                    price = unitPrice,
                    merchantPrice = totalPrice,
                    stackCount = stackCount,
                    observedAt = observedAt,
                }
                capturedCount = capturedCount + 1
            end
        end
    end

    if changedCount > 0 then
        cache.revision = (tonumber(cache.revision) or 0) + 1
    end
    NotifyPriceChange(changedCount)
    return capturedCount, changedCount
end

if GAM.RegisterEvent then
    GAM:RegisterEvent("MERCHANT_SHOW", function()
        merchantOpen = true
        VendorPrices.CaptureMerchant()
    end)
    GAM:RegisterEvent("MERCHANT_CLOSED", function() merchantOpen = false end)
    GAM:RegisterEvent("MERCHANT_UPDATE", function()
        VendorPrices.CaptureMerchant()
    end)
end
