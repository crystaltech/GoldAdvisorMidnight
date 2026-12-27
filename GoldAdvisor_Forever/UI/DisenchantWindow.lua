-- GoldAdvisor_Forever/UI/DisenchantWindow.lua
-- The Disenchanting page of the Strats tab, opened from the Tools menu: the gear in
-- your bags with what it is worth disenchanted and sold, crafts worth disenchanting, and
-- a button that disenchants the next ticked piece.
-- Module: GAM.UI.DisenchantWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.DisenchantWindow = UI
local Common = GAM.UI.MainWindowCommon

local BUTTON_HEIGHT = 28
local host, idleButton, castButton, target
local Redraw

local function L(key, ...) return string.format(GAM.L[key], ...) end
local function Money(copper) return GAM.Pricing.FormatPrice(math.floor(copper)) end

local function AuctionText(sale, own)
    if not sale then return L("DE_AH_NONE") end
    return L(own and "DE_AH" or "DE_AH_OTHER", Money(sale))
end

local function PieceDetail(piece)
    local parts = {}
    if piece.better then
        parts[1] = (piece.better == "disenchant" and "|cff83e896" or "|cffffc46b")
            .. L(piece.better == "disenchant" and "DE_BEST_DISENCHANT" or "DE_BEST_SELL") .. "|r"
    end
    parts[#parts + 1] = piece.bound and L("DE_BOUND") or AuctionText(piece.sale, piece.saleOwn)
    if (piece.vendor or 0) > 0 then parts[#parts + 1] = L("DE_VENDOR", Money(piece.vendor)) end
    return table.concat(parts, " · ")
end

local function Entries()
    local entries, namesMissing = {}, false
    for _, piece in ipairs(GAM.Disenchant.InBags()) do
        if not piece.vendor then
            namesMissing = true
            GAM.ItemInfoCache.RequestLoad(piece.itemID)
        end
        entries[#entries + 1] = { item = piece, name = piece.link or (GAM.ItemCost.Name(piece.itemID)), ticked = piece.on,
            detail = PieceDetail(piece), value = piece.value and Money(piece.value) or L("CR_NO_PRICE"),
            muted = piece.better == "sell" }
    end
    for _, craft in ipairs(GAM.Disenchant.Crafts()) do
        local name, loaded = GAM.ItemCost.Name(craft.itemID)
        namesMissing = namesMissing or not loaded
        entries[#entries + 1] = { item = craft, name = name, value = Money(craft.value),
            detail = L("DE_CRAFT_ROW", Money(craft.cost), Money(craft.gain)) .. " · " .. AuctionText(craft.sale, true) }
    end
    return entries, namesMissing
end

local function ShowTooltip(tooltip, item)
    if item.bag then tooltip:SetBagItem(item.bag, item.slot) else tooltip:SetItemByID(item.itemID) end
    tooltip:AddLine(" ")
    tooltip:AddLine(L("DE_TIP_GIVES"), 0.8, 0.8, 0.85)
    local countsLess = false
    for _, material in ipairs(item.materials or GAM.Disenchant.Materials(item.itemID)) do
        local net = GAM.Market.ExpectedNetSale(material.itemID)
        countsLess = countsLess or net and net < GAM.Market.NetSale(material.itemID)
        tooltip:AddDoubleLine(string.format("%.2f x %s", material.qty, GAM.Disenchant.MaterialName(material.itemID)),
            net and Money(net * material.qty) or L("CR_NO_PRICE"), 1, 1, 1, 1, 1, 1)
    end
    if countsLess then tooltip:AddLine(L("DE_TIP_USUAL"), 1, 0.82, 0, true) end
    if item.strategyID and not GAM.Importer.GetStratByID(item.strategyID) then
        tooltip:AddLine(L("DE_TIP_GEAR_OFF"), 0.65, 0.65, 0.65, true)
    end
end

-- ===== The button =====
-- Only a secure button may cast. Whatever a secure button is anchored to or a child of
-- can no longer be moved or hidden in combat, so this one belongs to the screen, is laid
-- over the page's own button by position, and is hidden before combat starts.

local function PlaceCastButton()
    -- Clicking the window raises it, and the page's button with it.
    local strata, level = idleButton:GetFrameStrata(), idleButton:GetFrameLevel() + 5
    if castButton:GetFrameStrata() ~= strata then castButton:SetFrameStrata(strata) end
    if castButton:GetFrameLevel() ~= level then castButton:SetFrameLevel(level) end
    castButton:SetAlpha(idleButton:GetEffectiveAlpha())   -- the window fades while you move
    local ratio = idleButton:GetEffectiveScale() / UIParent:GetEffectiveScale()
    local left, bottom, width = idleButton:GetLeft(), idleButton:GetBottom(), idleButton:GetWidth()
    if not (left and bottom) then return end
    left, bottom, width = left * ratio, bottom * ratio, width * ratio
    if castButton.left == left and castButton.bottom == bottom and castButton.width == width then return end
    castButton.left, castButton.bottom, castButton.width = left, bottom, width
    castButton:ClearAllPoints()
    castButton:SetPoint("BOTTOMLEFT", UIParent, "BOTTOMLEFT", left, bottom)
    castButton:SetSize(width, BUTTON_HEIGHT * ratio)
end

local function HideCastButton()
    if not InCombatLockdown() then castButton:Hide() end
end

local function SetTarget(piece)
    target = piece
    castButton:SetAttribute("type1", piece and "spell" or nil)
    castButton:SetAttribute("target-bag", piece and piece.bag or nil)
    castButton:SetAttribute("target-slot", piece and piece.slot or nil)
end

local function CreateCastButton()
    castButton = CreateFrame("Button", nil, UIParent, "SecureActionButtonTemplate, UIPanelButtonTemplate")
    castButton:Hide()
    castButton:RegisterForClicks("LeftButtonUp")
    castButton:SetAttribute("useOnKeyDown", false)
    castButton:SetAttribute("spell", GAM.Disenchant.SPELL)
    Common.StyleComfortableButton(castButton, true)
    -- The bags may have changed since the button was drawn: never cast on another item.
    castButton:SetScript("PreClick", function()
        if InCombatLockdown() or (target and GAM.Disenchant.IsInPlace(target)) then return end
        SetTarget(nil)
        print("|cffff8800[GAF]|r " .. L("DE_MOVED"))
    end)
    castButton:SetScript("PostClick", function() UI.Refresh() end)
end

local function DrawButton()
    if InCombatLockdown() then
        idleButton:SetText(L("DE_COMBAT"))
        return
    end
    local first, count = nil, 0
    for _, piece in ipairs(GAM.Disenchant.InBags()) do
        if piece.on then first, count = first or piece, count + 1 end
    end
    local known = GAM.Disenchant.IsKnown()
    idleButton:SetText(L(known and "DE_NOTHING_TICKED" or "DE_CANNOT"))
    SetTarget(known and first or nil)
    if not target then castButton:Hide() return end
    local name = GAM.ItemCost.Name(first.itemID)
    castButton:SetText(count > 1 and L("DE_BUTTON_OF", name, count) or L("DE_BUTTON", name))
    PlaceCastButton()
    castButton:Show()
end

function UI.Refresh()
    if not (host and host:IsVisible()) then return end
    Redraw()
    DrawButton()
end

function UI.Embed(parent)
    if host then return end
    Redraw, host = GAM.UI.ListPage.Create(parent, { title = L("DE_TITLE"), valueTitle = L("DE_VALUE"),
        footer = L("DE_FOOTER"), empty = L("DE_EMPTY"), scanLabel = L("DE_SCAN"), scanTip = L("DE_SCAN_TIP"),
        scan = GAM.Disenchant.Scan, entries = Entries, showTooltip = ShowTooltip, bottomSpace = BUTTON_HEIGHT + 6,
        onTick = function(piece, on) GAM.Disenchant.Tick(piece, on); UI.Refresh() end })
    idleButton = CreateFrame("Button", nil, host, "UIPanelButtonTemplate")
    idleButton:SetHeight(BUTTON_HEIGHT)
    idleButton:SetPoint("BOTTOMLEFT", 6, 4); idleButton:SetPoint("BOTTOMRIGHT", -6, 4)
    Common.StyleComfortableButton(idleButton, true)
    idleButton:SetEnabled(false)
    CreateCastButton()
    host:HookScript("OnShow", function() UI.Refresh() end)
    host:HookScript("OnHide", HideCastButton)
    -- The button follows the window while it is dragged, resized or raised.
    host:SetScript("OnUpdate", function() if castButton:IsShown() and not InCombatLockdown() then PlaceCastButton() end end)
    local events = CreateFrame("Frame")
    events:RegisterEvent("PLAYER_REGEN_DISABLED"); events:RegisterEvent("PLAYER_REGEN_ENABLED")
    events:SetScript("OnEvent", function(_, event)
        -- Fired just before the game locks secure buttons.
        if event == "PLAYER_REGEN_DISABLED" then castButton:Hide(); idleButton:SetText(L("DE_COMBAT")) else UI.Refresh() end
    end)
    GAM.Posting.OnChange(function() if host:IsVisible() then DrawButton() end end)
end
