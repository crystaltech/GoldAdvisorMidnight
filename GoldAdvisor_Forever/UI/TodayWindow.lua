-- GoldAdvisor_Forever/UI/TodayWindow.lua
-- The Today tab: the next steps from GAM.Today, one card each. A card's button
-- opens the tab or window where the step is done, starts the price scan, or queues the
-- suggested crafts (View shows their details first). Also the "keep in stock"
-- number, set with a right-click on a strategy.
-- Module: GAM.UI.TodayWindow

local ADDON_NAME, GAM = ...
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.TodayWindow = UI
local Common = GAM.UI.MainWindowCommon

local host, scroll, content, footer, emptyText
local cards = {}

local GREEN, GOLD, BLUE, AMBER = { 0.51, 0.91, 0.59 }, { 1, 0.82, 0 }, { 0.45, 0.70, 1 }, { 1, 0.77, 0.42 }
local COLORS = { mail = AMBER, cancel = AMBER, scan = BLUE, buy = BLUE, cooldown = BLUE, pick = GOLD, crate = GOLD, writ = GOLD, learn = GOLD,
    send = BLUE, profession = BLUE, start = GOLD, post = GREEN, craft = GREEN, keep = GREEN, more = GREEN }

local function L(key, ...) return string.format(GAM.L[key], ...) end

local function ActionLabel(step)
    if step.crafts then return Common.QueueLabel(step.crafts) end
    if step.strategyID then return L("TD_VIEW") end
    if step.kind == "cooldown" then return L("TD_COOLDOWNS") end
    if step.kind == "start" then return L("BTN_LEVELING") end
    if step.profession then return L("TD_OPEN") end
    if step.kind == "scan" then return L(GAM.AHScan.IsScanning() and "BTN_SCAN_STOP" or "BTN_SCAN_ALL") end
    return step.tab and L(({ strategies = "WF_STRATS", shopping = "WF_SHOPPING", queue = "WF_QUEUE", posting = "WF_POSTING",
        crates = "TD_VIEW", writs = "TD_VIEW", learn = "TD_VIEW", sendmail = "TD_VIEW" })[step.tab])
end

local function RunAction(step)
    if step.crafts then
        local ok, err = GAM.CraftPlan.QueueMore(step.strategyID, step.patchTag, step.crafts)
        print("|cffffd100[GAF]|r " .. tostring(ok and GAM.CraftPlan.message or err))
        UI.Refresh()
    elseif step.strategyID then GAM.UI.MainWindow.OpenStrategy(step.strategyID)
    elseif step.kind == "cooldown" then GAM.UI.CooldownTrackerWindow.Show()
    elseif step.kind == "start" then GAM.UI.LevelingWindow.Show()
    elseif step.profession then
        if not C_TradeSkillUI.OpenTradeSkill(GAM.C.PROFESSION_SKILL_LINES[step.profession]) then
            print("|cffffd100[GAF]|r " .. L("TD_OPEN_REFUSED", step.profession))
        end
    elseif step.kind == "scan" then GAM.UI.MainWindow.ScanScope("mine"); UI.Refresh()
    elseif step.recipient then
        GAM.AltMail.SetRecipient(step.recipient)
        GAM.UI.MainWindow.OpenWorkspace(step.tab)
    elseif step.tab then GAM.UI.MainWindow.OpenWorkspace(step.tab) end
end

-- What the suggested crafts earn and take; the card itself stays short.
local function ShowBatchTooltip(card)
    local step = card.step
    local info = step and step.crafts and GAM.BatchInfo.Describe(step.strategyID, step.patchTag, step.crafts)
    if not info then GameTooltip:Hide(); return end
    local unknown = L("TD_TIP_UNKNOWN")
    local noTime = info.waitsForCooldown and L("TD_TIP_COOLDOWN") or unknown
    local function Money(copper) return copper and GAM.Pricing.FormatPrice(math.floor(copper)) end
    GameTooltip:SetOwner(card, "ANCHOR_RIGHT")
    GameTooltip:SetText(step.title, 1, 0.82, 0, 1, true)
    for _, line in ipairs({
        { "TD_TIP_PROFIT", Money(info.profit) },
        { "TD_TIP_PER_MINUTE", Money(info.profitPerMinute) or noTime },
        { "TD_TIP_TIME", info.seconds and GAM.CooldownTracker.FormatDuration(info.seconds) or noTime },
        { "TD_TIP_MATERIAL_SLOTS", info.materialSlots or unknown },
        { "TD_TIP_PRODUCT_SLOTS", info.productSlots or unknown },
        { "TD_TIP_PRICES", Common.FormatAge(info.pricedAt) },
        { "TD_TIP_SALES_DAYS", info.salesDays and string.format("%.1f", info.salesDays) or L("TD_TIP_NO_SALES") },
    }) do
        GameTooltip:AddDoubleLine(L(line[1]), tostring(line[2]), 0.8, 0.8, 0.85, 1, 1, 1)
    end
    if info.saleNote then GameTooltip:AddLine(info.saleNote, 1, 0.82, 0, true) end
    if step.marginWanted then GameTooltip:AddLine(L("TD_TIP_MARGIN", step.marginWanted), 1, 0.82, 0, true)
    elseif step.wanted then GameTooltip:AddLine(L("TD_TIP_BEST_SIZE", step.wanted), 1, 0.82, 0, true)
    elseif step.listedFor then GameTooltip:AddLine(L("TD_TIP_LISTED", step.listedFor, step.asked), 1, 0.82, 0, true) end
    GameTooltip:AddLine(L("TD_TIP_NOTE"), 0.65, 0.65, 0.65, true)
    GameTooltip:Show()
end

local function Card(index)
    if cards[index] then return cards[index] end
    local card = GAM.UI.StepCard.Create(content)
    card:EnableMouse(true)
    card:SetScript("OnEnter", function() GAM.Log.Try("Today craft tooltip", ShowBatchTooltip, card) end)
    card:SetScript("OnLeave", function() GameTooltip:Hide() end)
    card.action:SetScript("OnClick", function() RunAction(card.step) end)
    card.look:SetScript("OnClick", function() GAM.UI.MainWindow.OpenStrategy(card.step.strategyID, card.step.crafts) end)
    cards[index] = card
    return card
end

function UI.Refresh()
    -- Visible, not just shown: the tab stays shown inside a closed window.
    if not host or not host:IsVisible() then return end
    local steps, y = GAM.Today.Steps(), 0
    content:SetWidth(math.max(1, scroll:GetWidth()))
    for index, step in ipairs(steps) do
        local card = Card(index)
        card.step = step
        card:Show()
        local height = card:Fill(step.title, step.body, ActionLabel(step), COLORS[step.kind], step.crafts and L("TD_VIEW"))
        card:ClearAllPoints()
        card:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -y)
        card:SetPoint("RIGHT", content, "RIGHT", 0, 0)
        card:SetHeight(height)
        -- The list changed under the pointer: the tooltip follows the card's new step.
        if GameTooltip:IsShown() and GameTooltip:GetOwner() == card then
            GAM.Log.Try("Today craft tooltip", ShowBatchTooltip, card)
        end
        y = y + height + 6
    end
    for index = #steps + 1, #cards do cards[index].step = nil; cards[index]:Hide() end
    local nothingToDo = GAM.Today.EmptyText(steps)
    emptyText:SetShown(nothingToDo ~= nil)
    emptyText:SetText(nothingToDo or "")
    emptyText:SetWidth(math.max(1, content:GetWidth() - 12))
    emptyText:ClearAllPoints(); emptyText:SetPoint("TOPLEFT", 6, -y - 10)
    if nothingToDo then y = y + 10 + emptyText:GetStringHeight() end
    local muted = Common.ThemeColor("muted")
    emptyText:SetTextColor(unpack(muted)); footer:SetTextColor(unpack(muted))
    content:SetHeight(math.max(1, y))
    if scroll.ScrollBar then scroll.ScrollBar:SetShown(content:GetHeight() > scroll:GetHeight()) end
end

if GAM.Log and GAM.Log.Timed then UI.Refresh = GAM.Log.Timed("Today tab redraw", UI.Refresh) end

local function Text(parent, size)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    Common.ApplyFontSize(fs, size)
    fs:SetJustifyH("LEFT"); fs:SetWordWrap(true)
    return fs
end

function UI.Embed(parent)
    if host then return end
    host = CreateFrame("Frame", nil, parent)
    host:SetAllPoints(parent)
    scroll = CreateFrame("ScrollFrame", nil, host, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", host, "TOPLEFT", 6, -2)
    scroll:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -24, 34)
    content = CreateFrame("Frame", nil, scroll); content:SetSize(400, 1); scroll:SetScrollChild(content)
    scroll:SetScript("OnSizeChanged", function() UI.Refresh() end)
    emptyText = Text(content, 12)
    footer = Text(host, 10)
    footer:SetPoint("BOTTOMLEFT", 6, 4); footer:SetPoint("RIGHT", -6, 0)
    footer:SetText(L("TD_FOOTER"))
    -- Opening the tab prices the known recipes again: one may have been learned.
    host:SetScript("OnShow", function() GAM.Today.Invalidate(); UI.Refresh() end)
    GAM.Posting.OnChange(UI.Refresh)
    GAM.Today.OnPriced(UI.Refresh)
end

-- ===== Keep in stock =====

-- What a strategy's tooltip says about it, or nil when it has no count to keep.
function UI.KeepHint(strat)
    if not GAM.Restock.CanKeep(strat) then return nil end
    local units = GAM.Restock.GetKeep(strat.id)
    return units and L("TT_KEEP_SET", units) or L("TT_KEEP_HINT")
end

function UI.OpenKeep(strat)
    if not GAM.Restock.CanKeep(strat) then return end
    local units = GAM.Restock.GetKeep(strat.id)
    local function Save(value) GAM.Restock.SetKeep(strat.id, value); UI.Refresh() end
    GAM.UI.InputPopup.Open({
        title = L("KEEP_TITLE", strat.stratName),
        info = L("KEEP_INFO", GAM.Stock.Owned(strat.outputs[1].itemIDs[1]).total),
        help = L("KEEP_HELP"),
        value = units and tostring(units) or "",
        saveLabel = L("KEEP_SAVE"),
        onSave = function(text)
            local value = tonumber(text)
            if not value or value < 1 or value > 100000 or value % 1 ~= 0 then return L("KEEP_INVALID") end
            Save(value)
        end,
        clearLabel = L("KEEP_CLEAR"),
        canClear = units ~= nil,
        onClear = function() Save(nil) end,
    })
end
