-- GoldAdvisor_Forever/UI/CrateWindow.lua
-- The Waylaid Crates page of the Strats tab, opened from the Tools menu:
-- every crate with its cheapest fill, the cheapest Merchant's Favor first.
-- Module: GAM.UI.CrateWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.CrateWindow = UI

local function L(key, ...) return string.format(GAM.L[key], ...) end

local function ShowTooltip(tooltip, crate)
    tooltip:SetText(GAM.ItemCost.Name(crate.itemID), 1, 0.82, 0)
    tooltip:AddLine(L("CR_FILL_ONE_OF"), 0.8, 0.8, 0.85)
    for _, line in ipairs(GAM.Crates.TooltipLines(crate)) do
        local g, b = line[3] and 0.82 or 1, line[3] and 0 or 1
        tooltip:AddDoubleLine(line[1], line[2], 0.8, 0.8, 0.85, 1, g, b)
    end
    tooltip:AddLine(L("CR_TIP_NOTE"), 0.65, 0.65, 0.65, true)
end

local function Entries()
    local entries, namesMissing = {}, false
    for index, crate in ipairs(GAM.Crates.List()) do
        local name, nameLoaded = GAM.Crates.ShortName(crate.itemID)
        local detail, fillLoaded = L("CR_NO_FILL"), true
        if crate.best then
            local bundleName
            bundleName, fillLoaded = GAM.ItemCost.BundleName(crate.best)
            detail = L("CR_ROW_FILL", bundleName, GAM.ItemCost.BundleCost(crate.best))
        end
        if not crate.usable then detail = L("CR_NEEDS_LEVEL", crate.level) .. " " .. detail end
        namesMissing = namesMissing or not nameLoaded or not fillLoaded
        entries[index] = { item = crate, name = name, held = crate.held, detail = detail, muted = not crate.usable,
            value = crate.perFavor and GAM.Pricing.FormatPrice(math.floor(crate.perFavor)) }
    end
    return entries, namesMissing
end

function UI.Embed(parent)
    UI.Refresh = GAM.UI.ListPage.Create(parent, { title = L("CR_TITLE"), valueTitle = L("CR_PER_FAVOR"),
        footer = L("CR_FOOTER"), scanLabel = L("CR_SCAN"), scanTip = L("CR_SCAN_TIP"), scan = GAM.Crates.Scan,
        entries = Entries, showTooltip = ShowTooltip })
end
