-- GoldAdvisor_Forever/UI/ManualPrice.lua
-- Manual input prices: right-click a material row to set or clear your own
-- price. Used by the main window's detail panel.
-- Only active when Settings > Pricing > "Manual material prices" is on.
-- Module: GAM.UI.ManualPrice

local ADDON_NAME, GAM = ...
local ManualPrice = {}
GAM.UI.ManualPrice = ManualPrice

local Common = GAM.UI.MainWindowCommon

local function L(key, fallback)
    return (GAM.L and GAM.L[key]) or fallback
end

local function Enabled()
    return GAM.Pricing and GAM.Pricing.ManualPricesEnabled and GAM.Pricing.ManualPricesEnabled()
end

-- GetManualPrice(itemID, patchTag) → copper or nil (nil also when the feature is off).
function ManualPrice.Get(itemID, patchTag)
    return Enabled() and GAM.Pricing.GetPriceOverride(itemID, patchTag) or nil
end

-- Price cell text: an amber dot marks a manual price.
function ManualPrice.DecoratePrice(text, itemID, patchTag)
    if ManualPrice.Get(itemID, patchTag) == nil then return text end
    return Common.StatusDot("warn", 10) .. " " .. text
end

-- Names of the shown materials that use a manual price, for the strategy note.
function ManualPrice.NamesInUse(reagentMetrics, patchTag)
    local names = {}
    if not Enabled() then return names end
    for _, metric in ipairs(reagentMetrics or {}) do
        if not metric.crafted and ManualPrice.Get(metric.itemID, patchTag) ~= nil then
            names[#names + 1] = metric.name or tostring(metric.itemID)
        end
    end
    return names
end

function ManualPrice.NoteText(reagentMetrics, patchTag)
    local names = ManualPrice.NamesInUse(reagentMetrics, patchTag)
    if #names == 0 then return nil end
    return Common.StatusDot("warn", 10) .. " "
        .. string.format(L("MANUAL_PRICES_IN_USE", "Your prices: %s"), table.concat(names, ", "))
end

-- Extra tooltip lines for a material row (tt = row._metricTooltip).
function ManualPrice.AddTooltipLines(tt)
    if not (tt and tt.kind == "reagent" and tt.itemID and Enabled()) then return end
    if tt.crafted then
        GameTooltip:AddLine(L("TT_MANUAL_PRICE_CRAFTED",
            "Crafted here: set your prices on its materials instead."), 0.75, 0.75, 0.75, true)
        return
    end
    local manual = ManualPrice.Get(tt.itemID, tt.patchTag)
    if manual ~= nil then
        local market = GAM.Pricing.GetMarketPrice(tt.itemID, tt.patchTag, tt.needToBuy)
        GameTooltip:AddLine(string.format(L("TT_MANUAL_PRICE_SET", "Your price: %s (market: %s)"),
            GAM.Pricing.FormatPrice(manual),
            market and GAM.Pricing.FormatPrice(market) or "—"), 1, 0.82, 0)
    end
    GameTooltip:AddLine(L("TT_MANUAL_PRICE_HINT", "Right-click to set your own price."),
        0.75, 0.75, 0.75, true)
end

local function Refresh()
    if GAM.UI.MainWindow and GAM.UI.MainWindow.Refresh then GAM.UI.MainWindow.Refresh() end
    if GAM.UI.CraftPlanWindow and GAM.UI.CraftPlanWindow.Refresh then GAM.UI.CraftPlanWindow.Refresh() end
end

local function MoneyText(copper)
    local gold = copper / 10000
    if gold == math.floor(gold) then return tostring(gold) end
    return (string.format("%.4f", gold):gsub("0+$", ""))
end

function ManualPrice.Open(itemID, name, patchTag, needToBuy)
    if not (itemID and Enabled()) then return end
    local market = GAM.Pricing.GetMarketPrice(itemID, patchTag, needToBuy)
    local manual = ManualPrice.Get(itemID, patchTag)
    GAM.UI.InputPopup.Open({
        title = string.format(L("MANUAL_PRICE_TITLE", "Your price for %s"), name or tostring(itemID)),
        info = string.format(L("MANUAL_PRICE_MARKET", "Market price: %s"), market and GAM.Pricing.FormatPrice(market) or "—"),
        help = L("MANUAL_PRICE_FORMAT", "e.g. 12.5 or 12g 50s"),
        value = (manual or market) and MoneyText(manual or market) or "",
        saveLabel = L("BTN_MANUAL_PRICE_SET", "Set price"),
        onSave = function(text)
            local copper = GAM.Pricing.ParseMoneyText(text)
            if not copper then return L("MANUAL_PRICE_INVALID", "Enter a price such as 12.5 or 12g 50s.") end
            GAM.Pricing.SetPriceOverride(itemID, copper, patchTag)
            Refresh()
        end,
        clearLabel = L("BTN_MANUAL_PRICE_CLEAR", "Use market"),
        canClear = manual ~= nil,
        onClear = function()
            GAM.Pricing.ClearPriceOverride(itemID, patchTag)
            Refresh()
        end,
    })
end

-- Row OnMouseUp helper: returns true when a right-click opened the price popup.
function ManualPrice.HandleRowClick(row, button)
    if button ~= "RightButton" or not Enabled() then return false end
    local tt = row and row._metricTooltip
    if not (tt and tt.kind == "reagent" and tt.itemID) or tt.crafted then return false end
    local display = row._itemDisplay
    ManualPrice.Open(tt.itemID, tt.name or (display and display.displayText), tt.patchTag, tt.needToBuy)
    return true
end
