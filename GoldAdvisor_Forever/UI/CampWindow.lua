-- GoldAdvisor_Forever/UI/CampWindow.lua
-- The Camp items page of the Strats tab, opened from the Tools menu: what
-- each one does at a campfire, who can place it and what it costs.
-- Module: GAM.UI.CampWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.CampWindow = UI

local function L(key, ...) return string.format(GAM.L[key], ...) end

-- The game's own tooltip says exactly what the item does.
local function ShowTooltip(tooltip, item)
    tooltip:SetItemByID(item.itemID)
    tooltip:AddLine(" ")
    local buy = GAM.ItemCost.Buy(item.itemID, 1)
    tooltip:AddDoubleLine(L("CM_BUY"), buy and GAM.Pricing.FormatPrice(buy) or L("CR_NO_PRICE"), 0.8, 0.8, 0.85, 1, 1, 1)
    local cost, names = GAM.Camp.Materials(item)
    tooltip:AddDoubleLine(L("CM_MATERIALS"), cost and GAM.Pricing.FormatPrice(math.floor(cost)) or L("CR_NO_PRICE"),
        0.8, 0.8, 0.85, 1, 1, 1)
    tooltip:AddLine(names, 0.65, 0.65, 0.65, true)
    local drop = item.data.drop
    tooltip:AddLine(drop and L("CM_BLUEPRINT", drop[1], drop[2]) or L("CM_TRAINER", item.data.profession), 0.8, 0.8, 0.85, true)
end

local function Entries()
    local entries, namesMissing = {}, false
    for index, item in ipairs(GAM.Camp.List()) do
        local name, loaded = GAM.ItemCost.Name(item.itemID)
        namesMissing = namesMissing or not loaded
        entries[index] = { item = item, name = name, held = item.held, muted = not item.usable, value = GAM.Camp.Cost(item),
            detail = L("CM_ROW", item.data.effect, item.data.profession, item.data.skill) }
    end
    return entries, namesMissing
end

function UI.Embed(parent)
    UI.Refresh = GAM.UI.ListPage.Create(parent, { title = L("CM_TITLE"), valueTitle = L("CM_COST"),
        footer = L("CM_FOOTER"), scanLabel = L("CM_SCAN"), scanTip = L("CM_SCAN_TIP"), scan = GAM.Camp.Scan,
        entries = Entries, showTooltip = ShowTooltip })
end
