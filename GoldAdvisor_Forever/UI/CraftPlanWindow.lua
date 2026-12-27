-- Craft Plan replaces the VI steps surface with shopping, crafting and outputs.
local ADDON_NAME, GAM = ...
local function L(key, fallback, ...)
    local value = (GAM.L and GAM.L[key]) or fallback
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end
GAM.UI = GAM.UI or {}
local UI = {}
GAM.UI.CraftPlanWindow = UI
local window, scroll, host, status, nextButton, stopButton, title
local rows, showHistory = {}, false
local busyRefresh = false
local shoppingAwaitingMaterials
local visibleRows = 0
local rankProposal, editing, nextAction
-- The completed count typed for a plan under review, kept through refreshes
-- until it is confirmed or cancelled: { plan, text }.
local reviewDraft
local embedded, viewMode = false, "queue"
local Plan = GAM.CraftPlan
local FinishEditing
-- In the workspace tab the queue follows the theme; the standalone window
-- keeps its own dark backdrop and fixed colors.
local function Muted()
    local common = GAM.UI.MainWindowCommon
    return embedded and common and common.ThemeHex and common.ThemeHex("muted") or "|cffaaaaaa"
end
local function Accent()
    local common = GAM.UI.MainWindowCommon
    return embedded and common and common.ThemeHex and common.ThemeHex("accent") or "|cffffdf70"
end
local function Dot(kind)
    local common = GAM.UI.MainWindowCommon
    return common and common.StatusDot and common.StatusDot(kind) or (kind == "ok" and "|cff88dd99+|r" or "|cffffaa55!|r")
end
local function Price(value)
    return value and GAM.Pricing.FormatPrice(math.ceil(value)) or "—"
end
-- Ranked items carry Blizzard's rank icon so Shopping and queue rows show
-- exactly which rank is bought or used, even before item data loads.
local function Rank(id)
    local api = C_TradeSkillUI
    for _, fn in ipairs({ api and api.GetItemReagentQualityByItemInfo, api and api.GetItemCraftedQualityByItemInfo }) do
        if type(fn) == "function" then
            local ok, rank = pcall(fn, id)
            rank = ok and tonumber(rank) or nil
            if rank and rank > 0 then return rank end
        end
    end
    return GAM.ItemRanks and GAM.ItemRanks[tonumber(id)] or nil
end
local function RankIcon(id)
    local rank = id and Rank(id)
    return rank and (" |A:Professions-ChatIcon-Quality-12-Tier" .. rank .. ":14:14|a") or ""
end
local function Name(id, fallback)
    return ((C_Item and C_Item.GetItemNameByID and C_Item.GetItemNameByID(id)) or fallback or tostring(id)) .. RankIcon(id)
end
local function Report(ok, err)
    if not ok then Plan.Notify(tostring(err or (GAM.L and GAM.L["WF_ACTION_UNAVAILABLE"] or "This action is not available."))) end
end
-- The game blocks a craft or purchase (ADDON_ACTION_BLOCKED) when the click
-- making it has already redrawn GAM's windows (seen in patch 12.1.7). A click
-- saves the quantity being typed and runs the action it showed with the
-- window's redraws held, then redraws once.
local clickActive, refreshWaiting = false, false
-- A changed queue needs other amounts than Quick Buy last listed.
local function RefreshQuickBuy()
    if GAM.QuickBuy and GAM.QuickBuy.RefreshPresentation then GAM.QuickBuy.RefreshPresentation() end
end
local function RunClick(action, ...)
    clickActive = true
    -- Protected so that a failing action cannot leave every later redraw
    -- held; its error is raised again after the redraw.
    local ok, err = pcall(function(...)
        if FinishEditing() then action(...) end
    end, ...)
    clickActive = false
    if refreshWaiting then
        refreshWaiting = false
        RefreshQuickBuy()
        UI.Refresh()
    end
    if not ok then error(err, 0) end
end
local function Button(parent, text, width, action)
    local button = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    button:SetSize(width, 26); button:SetText(text); button:SetScript("OnClick", function(...)
        RunClick(action, ...)
    end)
    local common = GAM.UI.MainWindowCommon
    if common and common.StyleComfortableButton then common.StyleComfortableButton(button, false) end
    return button
end
local function Text(parent, font)
    local text = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlight")
    local face, _, flags = text:GetFont()
    if face then text:SetFont(face, embedded and 11 or (font and 16 or 14), flags) end
    local common = GAM.UI.MainWindowCommon
    if embedded and common and common.ThemeColor then
        text:SetTextColor(unpack(common.ThemeColor("body")))
    else
        text:SetTextColor(0.95, 0.95, 0.95)
    end
    text:SetJustifyH("LEFT"); text:SetWordWrap(true)
    return text
end
FinishEditing = function(cancel)
    if not editing then return true end
    local draft = editing
    local value = draft.box:GetText()
    editing = nil
    draft.box:ClearFocus()
    local ok, err = true, nil
    if not cancel and tonumber(value) ~= draft.plan.target then
        ok, err = Plan.SetTarget(draft.plan, value)
    end
    draft.box:SetText(tostring(draft.plan.target))
    if not ok then Report(ok, err) end
    if not clickActive then RefreshQuickBuy() end
    UI.Refresh()
    return ok
end
local function Row(index)
    if rows[index] then return rows[index] end
    local row = CreateFrame("Frame", nil, host)
    row:SetHeight(54)
    row:SetPoint("TOPLEFT", host, "TOPLEFT", 0, -(index - 1) * 54)
    row:SetPoint("RIGHT", host, "RIGHT")
    row.bg = row:CreateTexture(nil, "BACKGROUND"); row.bg:SetAllPoints()
    row.bg:SetColorTexture(1, 1, 1, index % 2 == 1 and 0.055 or 0.015)
    -- The gold stripe of a selected strategy: this is the material the Buy button buys.
    row.accent = row:CreateTexture(nil, "ARTWORK"); row.accent:SetWidth(3)
    row.accent:SetPoint("TOPLEFT", 0, -1); row.accent:SetPoint("BOTTOMLEFT", 0, 1)
    row.accent:SetColorTexture(1, 0.82, 0, 0.9)
    row.label = Text(row); row.label:SetPoint("TOPLEFT", 10, -8); row.label:SetPoint("RIGHT", row, "RIGHT", -302, 0)
    row.amount = Text(row); row.amount:SetPoint("TOPRIGHT", row, "TOPRIGHT", -12, -10); row.amount:SetWidth(210)
    row.action = Button(row, "", 100, function() if row.click then row.click() end end)
    row.action:SetScript("OnClick", function()
        local click = row.click
        if click then RunClick(click) else FinishEditing() end
    end)
    row.action:SetPoint("RIGHT", row, "RIGHT", -8, 0)
    row.secondary = Button(row, "", 96, function() if row.other then row.other() end end)
    row.secondary:SetPoint("RIGHT", row.action, "LEFT", -5, 0)
    row.edit = CreateFrame("EditBox", nil, row, "InputBoxTemplate")
    row.edit:SetSize(70, 24); row.edit:SetPoint("RIGHT", row.secondary, "LEFT", -10, 0)
    row.edit:SetAutoFocus(false); row.edit:SetNumeric(true)
    row.edit:SetScript("OnEditFocusGained", function(self)
        if row.editPlan then editing = {plan = row.editPlan, box = self} end
    end)
    row.edit:SetScript("OnEditFocusLost", function(self)
        if editing and editing.box == self then FinishEditing() end
    end)
    row.edit:SetScript("OnEnterPressed", function(self)
        if row.editPlan then
            editing = editing or {plan = row.editPlan, box = self}
            FinishEditing()
        else
            reviewDraft = {plan = row.reviewPlan, text = self:GetText()}
            self:ClearFocus()
        end
    end)
    row.edit:SetScript("OnEscapePressed", function(self)
        if row.editPlan then FinishEditing(true) else reviewDraft = nil; self:ClearFocus() end
    end)
    row.editLabel = Text(row)
    row.editLabel:SetPoint("RIGHT", row.edit, "LEFT", -10, 0)
    row.editLabel:SetText((GAM.L and GAM.L["WF_TOTAL_CRAFTS"] or "Total crafts"))
    row:EnableMouse(true)
    row:SetScript("OnMouseDown", function() FinishEditing() end)
    row:SetScript("OnMouseUp", function(_, button)
        if button == "LeftButton" and row.purchaseItemID then RunClick(Plan.Buy, row.purchaseItemID) end
    end)
    row:SetScript("OnEnter", function()
        if row.itemID then
            GameTooltip:SetOwner(row, "ANCHOR_RIGHT"); GameTooltip:SetItemByID(row.itemID)
            if row.tip and GameTooltip.AddLine then GameTooltip:AddLine(row.tip, 0.85, 0.85, 0.85, true) end
            GameTooltip:Show()
        elseif row.tip then
            GameTooltip:SetOwner(row, "ANCHOR_RIGHT"); GameTooltip:SetText(row.tip, 1, 0.82, 0, 1, true); GameTooltip:Show()
        end
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    rows[index] = row
    return row
end
-- Free units, plus listed and returned-in-mail units: yours, just not free to use.
local function FreeText(output)
    local owned = GAM.Stock and GAM.Stock.Owned(output.itemID)
    local away = owned and (owned.listed + owned.mail) or 0
    if away > 0 then return L("WF_FREE_AWAY_COUNT", "%d free · %d listed/mail", output.free, away) end
    return L("WF_FREE_COUNT", "%d free (bags + banks)", output.free)
end

local function LayoutRows()
    if not host then return end
    local width = math.max(1, scroll:GetWidth())
    host:SetWidth(width)
    local offset = 0
    for i = 1, visibleRows do
        local row = rows[i]
        -- The client gives nil for an empty text.
        local hasRightSide = (row.amount:GetText() or "") ~= "" or row.action:IsShown() or row.secondary:IsShown() or row.edit:IsShown()
        local labelX = row.kind == "step" and 24 or 10
        row.label:ClearAllPoints()
        row.label:SetPoint("TOPLEFT", labelX, -8)
        local quantityX = embedded and math.floor(width * 0.6)
            or math.min(width - 230, math.max(340, width * 0.62))
        row.amount:ClearAllPoints()
        row.amount:SetPoint("TOPLEFT", row, "TOPLEFT", quantityX, -8)
        row.amount:SetWidth(math.max(60, width - quantityX - 10))
        local labelWidth = hasRightSide and quantityX - 40 or width - labelX - 10
        if row.kind == "review" then   -- its box and button stand to the right, with their margins
            labelWidth = width - labelX - row.edit:GetWidth() - row.action:GetWidth() - 44
        end
        row.label:SetWidth(math.max(1, labelWidth))
        local height = math.max(row.kind == "section" and 32 or 36, row.label:GetStringHeight() + 16, row.amount:GetStringHeight() + 16)
        if embedded and row.kind == "plan" then
            row.label:SetWidth(math.max(1, width - 20))
            row.action:ClearAllPoints(); row.action:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -8, 4)
            row.action:SetWidth(68)
            row.edit:ClearAllPoints(); row.edit:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 90, 5)
            height = row.label:GetStringHeight() + 46
        end
        if row.kind == "section" or row.kind == "plan" then offset = offset + (i > 1 and 14 or 0) end
        row:ClearAllPoints()
        row:SetPoint("TOPLEFT", host, "TOPLEFT", 0, -offset)
        row:SetPoint("RIGHT", host, "RIGHT")
        row:SetHeight(height)
        offset = offset + height
    end
    host:SetHeight(math.max(1, offset))
    scroll:SetVerticalScroll(math.min(scroll:GetVerticalScroll(), math.max(0, offset - scroll:GetHeight())))
end
function UI.Refresh()
    -- Embedded in the GAM window, the panel keeps its own shown flag while
    -- another tab (or a closed window) hides it: refresh only when on screen,
    -- or a bag update could switch from Details to the Craft Queue.
    local onScreen = window and (embedded and window:IsVisible() or (not embedded and window:IsShown()))
    if not onScreen or busyRefresh then return end
    if clickActive then refreshWaiting = true; return end
    -- Inventory events must not recycle the row underneath a quantity draft.
    -- A click commits the draft before its action (see RunClick).
    if editing then return end
    busyRefresh = true
    local advanceToQueue = false
    local ok, err = pcall(function()
        local data, projection = Plan.GetData(), Plan.Project()
        if embedded and viewMode == "shopping" then
            local awaiting = #projection.buys > 0 or next(data.incoming) ~= nil
            if shoppingAwaitingMaterials and not awaiting and not Plan.IsBusy() then
                for _, task in ipairs(projection.tasks) do
                    if task.ready > 0 and not task.plan.needsReview then advanceToQueue = true; break end
                end
            end
            shoppingAwaitingMaterials = awaiting
        end
        -- What the main button buys here and now; the material's row is marked with it.
        local purchase, purchaseProblem
        if embedded and viewMode == "shopping" and GAM.QuickBuy.GetContext() then
            local view = GAM.QuickBuy.GetPresentation()
            purchase = view and view.entry and view or nil
            purchaseProblem = view and view.problem
        end
        local unconfirmedNotice = Plan.UnconfirmedNotice()
        local index = 0
        local function Add(label, amount, action, click, otherText, other, tip)
            index = index + 1
            local row = Row(index)
            row.kind = "item"
            row.bg:SetColorTexture(1, 1, 1, 0)
            if row.largeText then
                -- Rows are recycled; only the budget row uses the larger size.
                local face, _, flags = row.label:GetFont()
                if face then row.label:SetFont(face, embedded and 11 or 14, flags) end
                row.largeText = nil
            end
            row.label:SetText(label); row.amount:SetText(amount or "")
            row.click, row.other, row.tip, row.itemID, row.editPlan = click, other, tip, nil, nil
            row.purchaseItemID = nil
            row.accent:Hide()
            row.action:SetWidth(100)
            row.action:ClearAllPoints(); row.action:SetPoint("RIGHT", row, "RIGHT", -8, 0)
            row.action:SetText(action or ""); row.action:SetShown(action ~= nil)
            row.action:SetEnabled(click ~= nil and not Plan.IsBusy())
            row.secondary:SetText(otherText or ""); row.secondary:SetShown(otherText ~= nil)
            row.secondary:SetEnabled(other ~= nil and not Plan.IsBusy())
            row.edit:Hide(); row.editLabel:Hide(); row:Show()
            return row
        end
        local function Section(label, caption)
            local row = Add(Accent() .. label .. "|r", caption and Muted() .. caption .. "|r")
            row.kind = "section"
            row.bg:SetColorTexture(1, 1, 1, 0.035)
            return row
        end
        title:SetText(#data.plans == 1 and L("WF_PLAN_TITLE_ONE", "Queue · %d strategy", #data.plans)
            or L("WF_PLAN_TITLE_MANY", "Queue · %d strategies", #data.plans))
        local empty = #data.plans == 0 and next(data.incoming) == nil
        if empty then
            Add(Accent() .. L("WF_QUEUE_EMPTY_TITLE", "Your queue is empty") .. "|r\n"
                .. L("WF_QUEUE_EMPTY_BODY", "On the Strats tab, pick a craft and press its gold Queue button. What it needs then shows on the Shopping tab."))
        else

        if not embedded or viewMode == "shopping" then
        if unconfirmedNotice then
            -- First: whether these arrived decides what is still missing.
            Add("|cffffaa55" .. unconfirmedNotice .. "|r").kind = "section"
            for id, incoming in pairs(data.incoming) do
                if incoming.unconfirmed then
                    local itemID = id
                    Add(Name(id) .. "\n|cffcccc88" .. GAM.L["WF_UNCONFIRMED_ROW"] .. "|r", tostring(incoming.unconfirmed)).itemID = id
                    Add(GAM.L["WF_UNCONFIRMED_CLEAR"], "", GAM.L["WF_CLEAR_HOLD"], function() Plan.ClearUnconfirmed(itemID) end)
                end
            end
        end
        Section((GAM.L and GAM.L["WF_MATERIALS"] or "Materials to buy"), (GAM.L and GAM.L["WF_QUANTITY"] or "Quantity needed"))
        if #projection.buys > 0 then Add((GAM.L and GAM.L["WF_SELECT_MATERIAL"] or "Select a material below to buy it.")) end
        if #projection.buys == 0 and not unconfirmedNotice then Add("|cff88cc99" .. L("WF_ACCOUNTED", "All materials accounted for") .. "|r") end
        -- Gold guard: warn before a shopping trip the player cannot finish,
        -- and offer craft counts that fit while keeping the reserve.
        local budget = GAM.CraftPlanBudget and GAM.CraftPlanBudget.Check(projection)
        if budget then
            -- Larger, multi-line summary so the gold check is noticed.
            local lines = {
                L("WF_BUDGET_COST", "Estimated cost: %s", Price(budget.cost)),
                L("WF_BUDGET_SPEND", "You can spend: %s (keeping %d%% of %s)",
                    Price(budget.spendable), budget.reserve, Price(budget.money)),
            }
            if budget.unpriced > 0 then
                lines[#lines + 1] = L("WF_BUDGET_UNPRICED", "%d materials have no price yet; the total may be higher.", budget.unpriced)
            end
            local action, click
            local label
            if not budget.short then
                label = "|cff88dd99" .. L("WF_BUDGET_OK_TITLE", "Within your gold budget") .. "|r\n" .. table.concat(lines, "\n")
            else
                label = "|cffffaa55" .. L("WF_BUDGET_SHORT_TITLE", "Not enough gold for these materials") .. "|r\n" .. table.concat(lines, "\n")
                local suggestions = budget.affordable and budget.suggestions or nil
                if suggestions then
                    if #suggestions == 1 then
                        action = L("WF_BUDGET_USE", "Use %d crafts", suggestions[1].target)
                        label = label .. "\n" .. L("WF_BUDGET_SUGGEST_ONE", "%d total crafts fit your budget.", suggestions[1].target)
                    else
                        local parts = {}
                        for _, entry in ipairs(suggestions) do parts[#parts + 1] = entry.plan.name .. " " .. entry.target end
                        action = L("WF_BUDGET_REDUCE", "Reduce crafts")
                        label = label .. "\n" .. L("WF_BUDGET_SUGGEST_MANY", "Fits your budget: %s.", table.concat(parts, ", "))
                    end
                    click = function()
                        GAM.CraftPlanBudget.Apply(suggestions)
                        UI.Refresh()
                    end
                else
                    label = label .. "\n" .. (budget.suggestions and #budget.suggestions > 1
                        and L("WF_BUDGET_NONE_EACH", "Not even one craft of each plan fits. Pause or remove a plan, lower the gold reserve in Settings > Pricing, or sell items first.")
                        or L("WF_BUDGET_NONE", "Not even one more craft fits. Lower the gold reserve in Settings > Pricing, or sell items first."))
                end
            end
            local row = Add(label, "", action, click)
            row.tip = L("WF_BUDGET_TIP", "Compares the shopping list with your gold, keeping the reserve set in Settings > Pricing. Suggested crafts use each plan's saved setup and the materials you already own.")
            local face, _, flags = row.label:GetFont()
            if face then row.label:SetFont(face, embedded and 13 or 16, flags) end
            row.largeText = true
        end
        for _, buy in ipairs(projection.buys) do
            -- At a vendor: what it asks now, as the button below does.
            local offer = GAM.VendorPrices.GetMerchantOffer(buy.itemID)
            local source = GAM.VendorPrices.ResolvePurchase(buy.itemID, buy.quantity, nil, offer)
            local row = Add(Name(buy.itemID, buy.name) .. "\n" .. Muted() .. (source == "vendor" and (GAM.L and GAM.L["WF_VENDOR"] or "Vendor") or (GAM.L and GAM.L["WF_AH"] or "Auction House")) .. "|r",
                tostring(buy.quantity))
            row.itemID = buy.itemID
            row.purchaseItemID = buy.itemID
            row.accent:SetShown(purchase ~= nil and purchase.entry.itemID == buy.itemID)
            row.tip = (GAM.L and GAM.L["WF_BUY_MATERIAL_TIP"] or "Click to buy this material. Other shortages stay on your shopping list.")
            local elsewhere = GAM.OtherCharacters.Summary(buy.itemID)
            if elsewhere then
                row.label:SetText(row.label:GetText() .. "\n|cff8cccff" .. elsewhere .. "|r")
                row.tip = row.tip .. "\n\n" .. GAM.L["OC_SHOPPING_TIP"] .. "\n"
                    .. table.concat(GAM.OtherCharacters.TooltipLines(buy.itemID), "\n")
            end
            if source ~= "vendor" and GAM.AHScan and GAM.AHScan.ComputePriceForQty then
                local _, _, _, _, _, depth = GAM.AHScan.ComputePriceForQty(buy.itemID, buy.quantity)
                if depth and depth.incomplete then
                    row.tip = row.tip .. "\n" .. L("WF_SHORT_MARKET", "Only %d listed on the Auction House; %d needed. The rest may cost more or be unavailable.", depth.filled, depth.requested)
                    row.label:SetText(row.label:GetText() .. " " .. Dot("warn"))
                end
            end
        end
        for id, incoming in pairs(data.incoming) do
            local itemID, quantity = id, incoming.quantity - (incoming.unconfirmed or 0)
            if quantity > 0 then
                local row = Add(Name(id) .. "\n|cffcccc88" .. L("WF_MAIL_ROW", "Purchased; collect from mailbox before crafting.") .. "|r", tostring(quantity))
                row.itemID = id
                Add((GAM.L and GAM.L["WF_COLLECT_CONFIRM"] or "Already collected? Confirm only after receiving this delivery."), "", (GAM.L and GAM.L["WF_COLLECTED"] or "Collected"), function()
                    Plan.ConfirmDelivery(itemID, quantity)
                end)
            end
        end
        end -- shopping
        if not embedded or viewMode == "queue" then
        Section((GAM.L and GAM.L["WF_QUEUE_CONCENTRATION_OFF"] or "Queue"), (GAM.L and GAM.L["WF_READY"] or "Remaining / Ready"))
        -- Plans of one recipe share the same surplus: offer extras once.
        local extrasOffered = {}
        local function ExtraOffer(plan)
            local recipe = plan.nodes and plan.nodes[plan.root] and plan.nodes[plan.root].recipeID
            if recipe and extrasOffered[recipe] then return 0 end
            local extra = Plan.ExtraCapacity and Plan.ExtraCapacity(plan) or 0
            if extra > 0 and recipe then extrasOffered[recipe] = true end
            return extra
        end
        for _, plan in ipairs(data.plans) do
            local saved = plan
            if Plan.IsFinished(plan) then
                -- Finished: one line. Clear saves its results to History.
                local made, left = 0, 0
                for id, qty in pairs(plan.outputs or {}) do made = made + qty; left = left + Plan.Count(id) end
                local done = Add(Dot("ok") .. " " .. Accent() .. plan.name .. "|r\n"
                    .. L("WF_PLAN_DONE_SUMMARY", "%d crafts done · %d made · %d still in bags or bank", plan.completed, made, left),
                    "", L("WF_CLEAR", "Clear"), function() rankProposal = nil; Plan.Archive(saved); UI.Refresh() end)
                done.kind = "plan"
                done.bg:SetColorTexture(0.5, 0.9, 0.6, 0.05)
                done.tip = L("WF_PLAN_DONE_TIP", "Finished. Clear moves it to History and keeps its break-even and your cost for the items it made. It also clears itself once those items are sold or gone.")
                done.edit:Hide(); done.editLabel:Hide()
                local extra = ExtraOffer(plan)
                if extra > 0 then
                    Add(string.format(GAM.L and GAM.L["WF_EXTRA_AVAILABLE"] or "%d additional crafts from unreserved materials in your bags and banks.", extra),
                        "", string.format(GAM.L and GAM.L["WF_QUEUE_MORE"] or "Queue %d more", extra),
                        function() Report(Plan.QueueExtras(saved, extra)) end)
                end
            else
            local row = Add(Accent() .. plan.name .. "|r\n" .. L("WF_PLAN_PROGRESS", "%d crafts completed · Saved setup · %s", plan.completed,
                plan.vi and L("WF_VI_ON", "VI on") or L("WF_VI_OFF", "VI off")),
                "", (GAM.L and GAM.L["WF_REMOVE"] or "Remove"), function() rankProposal = nil; Plan.Remove(saved); UI.Refresh() end)
            row.kind = "plan"
            row.bg:SetColorTexture(1, 0.82, 0.35, 0.055)
            row.tip = L("WF_SAVED_SETUP_TIP", "Total final recipe crafts. Enter or click away applies; Escape cancels. Quantities follow your saved setup. New scans and global rank/VI settings affect new entries, not this plan's saved choices.")
            row.editPlan = saved
            row.edit:ClearAllPoints(); row.edit:SetPoint("RIGHT", row.action, "LEFT", -16, 0)
            row.edit:SetText(tostring(plan.target)); row.edit:Show(); row.editLabel:Show()
            row.edit:SetEnabled(not Plan.IsBusy() and not plan.needsReview)
            if rankProposal and rankProposal.plan == plan then
                local proposal = rankProposal
                Add(proposal.summary, "", (GAM.L and GAM.L["WF_ACCEPT_RANKS"] or "Accept ranks"), function()
                    local ok, err = Plan.AcceptRankChange(proposal)
                    rankProposal = nil
                    Report(ok, err); UI.Refresh()
                end, (GAM.L and GAM.L["WF_CANCEL"] or "Cancel"), function() rankProposal = nil; UI.Refresh() end)
            end
            if plan.marketShort then
                local short = plan.marketShort
                local fit = short.fit or 0
                local canLower = fit >= math.max(1, plan.completed)
                local warn = Add("|cffffaa55" .. L("WF_SHORT_TITLE", "Not enough %s on the Auction House.",
                        (C_Item.GetItemNameByID and C_Item.GetItemNameByID(short.itemID)) or "?") .. "|r\n"
                    .. (canLower and L("WF_SHORT_BODY", "Buying stopped for this plan. The last scan supports %d crafts.", fit)
                        or L("WF_SHORT_BODY_NONE", "Buying stopped for this plan. The last scan supports no more crafts.")),
                    "", canLower and L("WF_SHORT_LOWER", "Lower to %d", fit) or (GAM.L and GAM.L["WF_REMOVE"] or "Remove"),
                    function()
                        if canLower then Report(Plan.FitToMarket(saved)) else Plan.Remove(saved) end
                        UI.Refresh()
                    end, L("WF_SHORT_RETRY_BUTTON", "Retry"), function() Report(Plan.RetryShort(saved)); UI.Refresh() end)
                warn.tip = L("WF_SHORT_TIP", "Quick Buy stopped buying this plan's other materials so they do not sit unused. Lower the plan to what the Auction House has, or Retry after a new scan.")
            end
            if plan.needsReview then
                local review = Add("|cffffaa55" .. L("WF_VERIFY_PROGRESS_TITLE", "Verify completed final crafts.") .. "|r\n"
                    .. L("WF_VERIFY_PROGRESS_BODY", "Enter the total completed count, including crafts outside GAF, then Confirm."), "", (GAM.L and GAM.L["WF_CONFIRM"] or "Confirm"), nil)
                review.kind = "review"
                review.edit:ClearAllPoints(); review.edit:SetPoint("RIGHT", review.action, "LEFT", -16, 0)
                review.edit:Show(); review.edit:SetEnabled(not Plan.IsBusy())
                review.reviewPlan = saved
                local draft = reviewDraft and reviewDraft.plan == saved and reviewDraft.text
                if not review.edit:HasFocus() then review.edit:SetText(draft or tostring(plan.completed)) end
                review.click = function()
                    local ok, err = Plan.ReviewProgress(saved, review.edit:GetText())
                    if ok then reviewDraft = nil end
                    Report(ok, err)
                end
                review.action:SetEnabled(not Plan.IsBusy())
            end
            local stepNumber = 0
            for _, task in ipairs(projection.tasks) do
                if task.plan == plan then
                    stepNumber = stepNumber + 1
                    local node = task.node
                    local parts = { task.final and L("WF_FINAL_RECIPE", "%s · final recipe", node.name)
                        or L("WF_INTERMEDIATE_RECIPE", "%s · intermediate", node.name), L("WF_EXACT_MATERIALS", "Exact materials per craft:") }
                    local gearText
                    if node.gearMode and node.gearMode ~= "current" then
                        local name = node.gearMode == "multicraft" and L("GEAR_MODE_MC", "Multicraft") or L("GEAR_MODE_RES", "Resourcefulness")
                        if node.gearMode == "legacy" then name = L("WF_UNKNOWN", "unknown") end
                        local equipped = GAM.CraftingStatsGear and GAM.CraftingStatsGear.IsEquipped(node.gearRequirement, node.recipeID, node.statProfileKey)
                        gearText = L("VI_GEAR_FORMAT", "Gear: %s", name) .. " " .. Dot(equipped and "ok" or "warn")
                        for _, slot in ipairs(node.gearRequirement and node.gearRequirement.slots or {}) do
                            if slot.link then parts[#parts + 1] = slot.link end
                        end
                    end
                    for _, reagent in ipairs(node.reagents) do
                        parts[#parts + 1] = reagent.quantity .. " x " .. Name(reagent.itemID, reagent.name)
                    end
                    local row = Add(Muted() .. stepNumber .. ".|r " .. node.name .. RankIcon(node.outputItemID) .. (task.final and " " .. Muted() .. L("WF_FINAL_TAG", "(final)") .. "|r" or ""),
                        L("WF_STEP_COUNTS", "%d remaining  ·  %s ready", task.crafts,
                            (task.ready > 0 and "|cff88dd99" or "|cffccaa77") .. task.ready .. "|r"),
                        nil, nil, nil, nil, table.concat(parts, "\n"))
                    row.kind = "step"
                    if gearText then row.label:SetText(row.label:GetText() .. "\n" .. gearText) end
                    -- Station this recipe needs; the dot shows whether it is in range now.
                    local station, stationMet = Plan.StationStatus(node)
                    if station then
                        row.label:SetText(row.label:GetText() .. "\n" .. L("WF_STATION_LINE", "Needs: %s", station)
                            .. (stationMet == nil and "" or (" " .. Dot(stationMet and "ok" or "warn"))))
                        local help = not stationMet and GAM.Camp.StationHelp(station)
                        if help then row.tip = row.tip .. "\n\n" .. help end
                    end
                    row.itemID = nil
                end
            end
            if plan.completed >= plan.target then
                Add("|cff88ee99" .. L("WF_REQUESTED_COMPLETE", "Requested crafts completed.") .. "|r")
                local extra = ExtraOffer(plan)
                if extra > 0 then
                    Add(string.format(GAM.L and GAM.L["WF_EXTRA_AVAILABLE"] or "%d additional crafts from unreserved materials in your bags and banks.", extra),
                        "", string.format(GAM.L and GAM.L["WF_QUEUE_MORE"] or "Queue %d more", extra),
                        function() Report(Plan.QueueExtras(saved, extra)) end)
                end
            elseif plan.optionalExtra then
                Add(L("WF_EXTRA_POLICY", "Optional: uses surplus after all regular jobs. No additional materials will be purchased."))
                local estimate = Plan.OutputBreakEven and Plan.OutputBreakEven(plan, plan.root)
                Add(L("WF_EXTRA_BREAK_EVEN", "Est. break-even / extra item: %s", estimate and Price(estimate) or L("WF_ESTIMATE_UNAVAILABLE", "unavailable"))
                    .. "\n" .. L("WF_ESTIMATE_BASIS", "Current material prices and expected yield with Multicraft and Resourcefulness; includes AH cut."))
            end
            end -- unfinished plan
        end
        if #data.plans == 0 then Add((GAM.L and GAM.L["WF_EMPTY_QUEUE"] or "On the Strats tab, pick a craft and press its gold Queue button.")) end

        local outputRows = Plan.OutputSummary(projection)
        if #outputRows > 0 then Section((GAM.L and GAM.L["WF_OUTPUTS"] or "Crafted outputs and leftovers"), (GAM.L and GAM.L["WF_OUTPUT_COUNTS"] or "Recorded / Free (bags + banks)")) end
        for _, output in ipairs(outputRows) do
            local estimate = output.breakEven and Price(output.breakEven) or L("WF_ESTIMATE_MISSING", "unavailable (missing or differing costs)")
            local row = Add(Name(output.itemID) .. "\n" .. L("WF_OUTPUT_BREAK_EVEN", "Est. break-even / item: %s", estimate),
                L("WF_RECORDED_COUNT", "%d recorded", output.produced) .. "\n" .. FreeText(output), nil, nil, nil, nil,
                (output.currentEstimate and L("WF_CURRENT_ESTIMATE_TIP", "Break-even uses current material prices and your expected yield, including Multicraft and Resourcefulness and the AH cut.")
                    or L("WF_SAVED_ESTIMATE_TIP", "Break-even from the strategy's pricing estimate, including expected bonus procs; recalculated when you change the craft count.")) .. "\n"
                .. L("WF_OUTPUT_TIP", "These are estimates, not actual acquisition costs. Recorded includes GAF batches only. Free counts your bags, bank, reagent bank and Warband bank, excludes all queue reservations, and may include previously owned stock. Free items may be sold or kept."))
            row.itemID = output.itemID
        end
        local hasHistory = false
        for _, saved in ipairs(data.plans) do if next(saved.history) then hasHistory = true; break end end
        if hasHistory then
        Add(Accent() .. L("WF_HISTORY", "Completed steps") .. "|r", "", showHistory and (GAM.L and GAM.L["WF_HIDE"] or "Hide") or (GAM.L and GAM.L["WF_SHOW"] or "Show"), function() showHistory = not showHistory; UI.Refresh() end)
        if showHistory then
            for _, plan in ipairs(data.plans) do
                for key, count in pairs(plan.history) do
                    Add((plan.nodes[key] and plan.nodes[key].name or key) .. "\n" .. plan.name, L("WF_DONE_COUNT", "%d done", count))
                end
            end
        end
        end -- history
        end -- queue
        end -- populated plan
        for i = index + 1, #rows do rows[i]:Hide() end
        visibleRows = index
        LayoutRows()
        local message = Plan.message
        if Plan.messageKind == "summary" then
            local remaining = 0
            for _, saved in ipairs(data.plans) do remaining = remaining + math.max(0, saved.target - saved.completed) end
            message = L("WF_QUEUE_SUMMARY", "%d final crafts remaining  ·  %d materials to buy", remaining, #projection.buys)
        end
        status:SetText(empty and "" or message)
        local busy = Plan.IsBusy()
        stopButton:SetShown(busy); stopButton:SetEnabled(busy)
        local nextTask, allocation, amount, reason = Plan.NextTask(projection)
        -- Lead with the combined shopping trip before offering early batches.
        -- Plans waiting on a short material do not hold up the others.
        local openBuys = #Plan.OpenBuys(projection)
        if openBuys > 0 or next(data.incoming) ~= nil then nextTask = nil end
        local needsReview = false
        for _, saved in ipairs(data.plans) do if saved.needsReview and not saved.paused then needsReview = true; break end end
        local label, action = (GAM.L and GAM.L["WF_PLAN_COMPLETE"] or "Plan complete"), nil
        if busy then
            label = (GAM.L and GAM.L["WF_CRAFTING"] or "Crafting...")
        elseif #data.plans == 0 then
            label = (GAM.L and GAM.L["WF_ADD_FROM_DETAILS"] or "Pick crafts on the Strats tab")
        elseif needsReview and not nextTask then
            -- Before buying: what is missing depends on the count.
            label = (GAM.L and GAM.L["WF_CONFIRM_PROGRESS"] or "Confirm progress above")
        elseif openBuys > 0 then
            label, action = (GAM.L and GAM.L["WF_BUY_MISSING"] or "Buy missing materials"), function() Plan.Buy() end
            if embedded then label, action = (GAM.L and GAM.L["WF_VIEW_SHOPPING"] or "View shopping list"), function() GAM.UI.MainWindow.OpenWorkspace("shopping") end end
        elseif nextTask then
            local opened = ProfessionsFrame and ProfessionsFrame:IsShown()
            if allocation then
                label = string.format(GAM.L and GAM.L["WF_CRAFT_NEXT_FORMAT"] or "Craft next: %s x%d", nextTask.node.name, amount)
                action = function() rankProposal = nil; Plan.Craft(nextTask) end
            elseif reason == "rank-mismatch" then
                label = (GAM.L and GAM.L["WF_REVIEW_RANK"] or "Review output rank")
                status:SetText(amount)
                action = function()
                    local preview, err = Plan.PreviewRankChange(nextTask)
                    if preview then rankProposal = preview; UI.Refresh()
                    else Report(false, err) end
                end
            elseif reason == "station" then
                local station = Plan.StationStatus(nextTask.node)
                label = L("WF_GO_TO_STATION", "Go to: %s", station or L("WF_UNKNOWN", "unknown"))
                status:SetText(amount)
            elseif reason == "gear-required" then
                label, action = L("WF_EQUIP_SAVED_SET", "Equip saved profession set"), function() Plan.EquipGear(nextTask) end
                status:SetText(amount)
            elseif reason == "setup-mismatch" then
                label, action = (GAM.L and GAM.L["WF_USE_SETUP"] or "Use current setup"), function() Report(Plan.RefreshStrategy(nextTask.plan)) end
                status:SetText(amount)
            elseif reason == "manual" then
                label, action = (GAM.L and GAM.L["WF_REVIEW_MANUAL"] or "Review manual progress"), function() Plan.BeginProgressReview(nextTask.plan) end
                status:SetText(amount)
            elseif not opened or reason == "open-recipe" then
                label, action = string.format(GAM.L and GAM.L["WF_OPEN_RECIPE_FORMAT"] or "Open recipe: %s", nextTask.node.name), function() Plan.OpenRecipe(nextTask) end
            else
                label = (GAM.L and GAM.L["WF_UNAVAILABLE"] or "Craft unavailable")
                status:SetText(tostring(amount))
            end
        elseif #projection.tasks == 0 and embedded and Plan.HasUnsoldOutputs(projection) then
            label, action = L("WF_POST_OUTPUTS", "Post what you made"), function() GAM.UI.MainWindow.OpenWorkspace("posting") end
        elseif #projection.tasks > 0 then
            label = unconfirmedNotice or next(data.incoming) and (GAM.L and GAM.L["WF_COLLECT_MAIL"] or "Collect materials from mailbox") or (GAM.L and GAM.L["WF_WAIT_MATERIALS"] or "Waiting for materials")
        else
            for _, saved in ipairs(data.plans) do
                if saved.optionalExtra and saved.completed < saved.target then
                    label = (GAM.L and GAM.L["WF_EXTRA_WAITING"] or "Extra crafts waiting for unreserved materials")
                    break
                end
            end
        end
        if embedded and viewMode == "shopping" then
            action = nil
            if #projection.buys > 0 then
                local context = GAM.QuickBuy and GAM.QuickBuy.GetContext and GAM.QuickBuy.GetContext()
                label = context == "vendor" and (GAM.L and GAM.L["WF_BUY_VENDOR"] or "Buy at vendor") or context == "auction" and (GAM.L and GAM.L["WF_BUY_AH"] or "Buy at Auction House")
                    or (GAM.L and GAM.L["WF_VISIT"] or "Visit a vendor or the Auction House")
                local available = false
                for _, buy in ipairs(projection.buys) do
                    if context == "vendor" and GAM.VendorPrices.GetMerchantOffer then
                        local offer = GAM.VendorPrices.GetMerchantOffer(buy.itemID)
                        local policy = GAM.VendorPrices.ShouldBuyAtMerchant
                        if offer and (not policy or policy(buy.itemID, buy.quantity, offer)) then available = true end
                    end
                    if context == "auction" and GAM.VendorPrices.ResolvePurchase(buy.itemID, buy.quantity) ~= "vendor" then
                        available = true
                    end
                end
                if context and not available then label = (GAM.L and GAM.L["WF_NONE_HERE"] or "No materials to buy here") end
                if available and not busy then action = function() Plan.Buy() end end
            else
                label = unconfirmedNotice or next(data.incoming) and (GAM.L and GAM.L["WF_COLLECT_MAIL"] or "Collect materials from mailbox") or (GAM.L and GAM.L["WF_ACCOUNTED"] or "All materials accounted for")
                for _, task in ipairs(projection.tasks) do
                    if task.ready > 0 and not task.plan.needsReview then
                        label, action = (GAM.L and GAM.L["WF_VIEW_QUEUE"] or "View queue"), function() GAM.UI.MainWindow.OpenWorkspace("queue") end
                        break
                    end
                end
            end
        end
        if purchase then
            status:SetText(purchase.item .. " · " .. purchase.quantity .. "\n" .. purchase.message)
            label = purchase.label
            local shownItemID, shownQuantity = purchase.entry.itemID, purchase.units
            action = purchase.enabled and function() GAM.QuickBuy.Buy(nil, shownItemID, shownQuantity) end or nil
        elseif purchaseProblem then
            status:SetText(purchaseProblem)
        end
        if embedded then
            nextButton:ClearAllPoints(); nextButton:SetPoint("BOTTOMLEFT", 6, 4)
            nextButton:SetPoint("BOTTOMRIGHT", busy and -88 or -6, 4)
        end
        if empty then
            label, action = L("WF_CHOOSE_CRAFT", "Choose a craft"), function() GAM.UI.MainWindow.OpenWorkspace("strategies") end
        end
        nextButton:SetText(label)
        nextButton:SetEnabled(action ~= nil)
        nextAction = action

    end)
    busyRefresh = false
    if ok and advanceToQueue then
        GAM.UI.MainWindow.OpenWorkspace("queue")
        return
    end
    if not ok then
        status:SetText(L("WF_PLAN_ERROR", "Queue: %s", tostring(err)))
        nextAction = nil
        nextButton:SetEnabled(false)
        if GAM.Log and GAM.Log.Error then GAM.Log.Error("Craft Plan render failed: %s", tostring(err)) end
    end
end
local function Build(parent)
    if window then return end
    Plan.Init()
    embedded = parent ~= nil
    window = CreateFrame("Frame", GAM.RuntimeName("GAMCraftPlanWindow"), parent or UIParent, "BackdropTemplate")
    if embedded then
        window:SetAllPoints(parent)
        window:SetClipsChildren(true)
    else
    local size = Plan.GetData().windowSize or {}
    window:SetSize(math.max(760, math.min(1600, tonumber(size.width) or 960)),
        math.max(460, math.min(1200, tonumber(size.height) or 720)))
    window:SetPoint("CENTER"); window:SetClampedToScreen(true)
    window:SetResizable(true)
    window:SetResizeBounds(760, 460, 1600, 1200)
    window._gamOpaqueBackground = true
    window:SetFrameStrata("DIALOG"); window:SetMovable(true); window:EnableMouse(true)
    window:RegisterForDrag("LeftButton"); window:SetScript("OnDragStart", window.StartMoving)
    window:SetScript("OnMouseDown", function() FinishEditing() end)
    window:SetScript("OnDragStop", window.StopMovingOrSizing)
    window:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1 })
    window:SetBackdropColor(0.18, 0.18, 0.20, 1); window:SetBackdropBorderColor(0.65, 0.59, 0.3, 1)
    end
    window:Hide()
    title = Text(window, "GameFontNormalLarge"); title:SetPoint("TOPLEFT", 16, -16)
    if embedded then title:Hide() else window._gamTitle = title end
    local close = CreateFrame("Button", nil, window, "UIPanelCloseButton"); close:SetPoint("TOPRIGHT", -1, -1)
    if embedded then close:Hide() end
    close:SetScript("OnClick", function() window:Hide() end)
    scroll = CreateFrame("ScrollFrame", nil, window, "UIPanelScrollFrameTemplate")
    scroll:SetPoint("TOPLEFT", embedded and 0 or 12, embedded and 0 or -52)
    scroll:SetPoint("BOTTOMRIGHT", embedded and -22 or -32, embedded and 86 or 110)
    host = CreateFrame("Frame", nil, scroll); host:SetWidth(824); host:SetHeight(1); scroll:SetScrollChild(host)
    scroll:SetScript("OnSizeChanged", LayoutRows)
    status = Text(window); status:SetPoint("BOTTOMLEFT", 16, 54); status:SetPoint("RIGHT", window, "RIGHT", -20, 0); status:SetHeight(48)
    nextButton = Button(window, L("WF_CRAFT_NEXT", "Craft next"), 420, function() if nextAction then nextAction() end end); nextButton:SetPoint("BOTTOMRIGHT", -24, 18)
    -- The one main action is gold on every workspace tab.
    local common = GAM.UI.MainWindowCommon
    if common and common.StyleComfortableButton then common.StyleComfortableButton(nextButton, true) end
    stopButton = Button(window, (GAM.L and GAM.L["WF_STOP"] or "Stop"), 74, Plan.Stop); stopButton:SetPoint("RIGHT", nextButton, "LEFT", -8, 0)
    if embedded then
        status:ClearAllPoints(); status:SetPoint("BOTTOMLEFT", 6, 36)
        status:SetPoint("RIGHT", window, "RIGHT", -6, 0); status:SetHeight(44)
        nextButton:ClearAllPoints(); nextButton:SetPoint("BOTTOMLEFT", 6, 4)
        nextButton:SetPoint("BOTTOMRIGHT", -6, 4)
        stopButton:ClearAllPoints(); stopButton:SetPoint("BOTTOMRIGHT", -6, 4)
        window:SetScript("OnShow", function()
            if GAM.QuickBuy and GAM.QuickBuy.RefreshPresentation then GAM.QuickBuy.RefreshPresentation() end
            UI.Refresh()
        end)
        window:SetScript("OnHide", function()
            FinishEditing()
            if GAM.QuickBuy and GAM.QuickBuy.RefreshPresentation then GAM.QuickBuy.RefreshPresentation() end
        end)
        return
    end
    local grip = CreateFrame("Button", nil, window)
    grip:SetSize(20, 20); grip:SetPoint("BOTTOMRIGHT", -2, 2)
    grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
    grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
    grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
    grip:SetScript("OnMouseDown", function(_, button)
        if button == "LeftButton" then window:StartSizing("BOTTOMRIGHT") end
    end)
    local function SaveSize()
        window:StopMovingOrSizing()
        Plan.GetData().windowSize = { width = window:GetWidth(), height = window:GetHeight() }
    end
    grip:SetScript("OnMouseUp", SaveSize)
    window:SetScript("OnHide", function() FinishEditing(); SaveSize(); Plan.Stop() end)
    local manager = GAM.UI.WindowManager
    if manager and manager.Register then manager.Register(window, "dialog") end
    if UISpecialFrames then table.insert(UISpecialFrames, window:GetName()) end
end
function UI.Show(strat, patchTag)
    if GAM.UI.MainWindow and GAM.UI.MainWindow.OpenWorkspace then
        return GAM.UI.MainWindow.OpenWorkspace("queue")
    end
    Build()

    window:SetScale((GAM.GetOption and GAM:GetOption("uiScale", 1)) or 1)
    window:Show(); window:Raise(); UI.Refresh()
end
function UI.Hide() if window then window:Hide() end end
function UI.IsShown() return window and window:IsShown() or false end
-- On screen, not just shown: the embedded panel keeps its own shown flag after
-- the GAM window closes, which kept Quick Buy hidden at the Auction House.
function UI.IsShoppingVisible()
    return embedded and viewMode == "shopping" and window and window:IsVisible() or false
end
function UI.Add(strat, patchTag)
    local workspace = GAM.UI.MainWindow and GAM.UI.MainWindow.OpenWorkspace
    if not workspace then Build() end
    if not FinishEditing() then return false end
    local ok, err = Plan.Add(strat, patchTag)
    Report(ok, err)
    -- Adding intentionally keeps the selected tab. Report the result outside
    -- the queue as well, so a hidden tab cannot swallow success or failure.
    print("|cffffd100[GAF]|r " .. Plan.message)
    if GAM.Log and GAM.Log.Info then GAM.Log.Info("Craft Queue: %s", Plan.message) end
    if workspace then UI.Refresh() else UI.Show(strat, patchTag) end
    return ok, err
end
function UI.Embed(parent) Build(parent) end
function UI.SetEmbeddedTab(tab)
    if viewMode ~= tab then shoppingAwaitingMaterials = nil end
    viewMode = tab
    if window then window:Show(); UI.Refresh() end
    if GAM.QuickBuy and GAM.QuickBuy.RefreshPresentation then GAM.QuickBuy.RefreshPresentation() end
end
function UI.FinishEditing() return FinishEditing() end

-- The Shopping budget depends on the player's gold, which changes outside
-- inventory events (sales, repairs, mail).
local moneyWatcher = CreateFrame("Frame")
if moneyWatcher.RegisterEvent then
    moneyWatcher:RegisterEvent("PLAYER_MONEY")
    moneyWatcher:SetScript("OnEvent", function()
        if UI.IsShoppingVisible() then UI.Refresh() end
    end)
end
