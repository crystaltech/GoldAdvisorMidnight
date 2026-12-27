-- Incoming purchases are reduced only after an observed buyer-mail collection
-- succeeds and its attachment reaches bags. Generic bag gains are not receipts.
local ADDON_NAME, GAM = ...
local function L(key, fallback, ...)
    local value = (GAM.L and GAM.L[key]) or fallback
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end
local Plan = GAM.CraftPlan
local receipts, installed = {}, false
local mailbox, observed, arrivals = false, nil, {}
local DELIVERY_GRACE_SECONDS = 5

function Plan.ConfirmDelivery(itemID, quantity)
    local incoming = Plan.GetData().incoming[itemID]
    quantity = tonumber(quantity)
    if not incoming or not quantity or quantity <= 0 or quantity % 1 ~= 0
        or quantity > incoming.quantity then return false end
    -- Explicit confirmation supersedes any pending observation for this item.
    -- Otherwise a delayed success can credit this delivery against a later buy.
    receipts[itemID] = nil
    arrivals[itemID] = nil
    incoming.quantity = incoming.quantity - quantity
    if incoming.unconfirmed then incoming.unconfirmed = math.min(incoming.unconfirmed, incoming.quantity) end
    if incoming.quantity == 0 then Plan.GetData().incoming[itemID] = nil end
    if incoming.quantity == 0 or not incoming.unconfirmed then GAM.QuickBuy.DropConfirmationWarning(itemID) end
    Plan.Notify(L("WF_DELIVERY_CONFIRMED", "Delivery confirmed. Remaining materials now use your bags and banks."))
    return true
end

-- The Auction House confirmed a purchase after all: it is in the mail like any other.
function Plan.ConfirmPurchase(itemID, quantity)
    local incoming = Plan.GetData().incoming[itemID]
    if not (incoming and incoming.unconfirmed) then return end
    local inDoubt = incoming.unconfirmed - quantity
    incoming.unconfirmed = inDoubt > 0 and inDoubt or nil
    Plan.Notify(L("WF_PURCHASE_RECORDED", "Auction purchase recorded. Collect it from the mailbox before crafting."))
end

-- The player says that purchases the Auction House never confirmed are not on their way
-- (or already collected): what is missing goes back on the shopping list.
function Plan.ClearUnconfirmed(itemID)
    local incoming = Plan.GetData().incoming[itemID]
    local quantity = incoming and incoming.unconfirmed
    if not quantity then return end
    incoming.unconfirmed = nil
    GAM.HistoryCapture.ForgetUnconfirmed(itemID)
    Plan.ConfirmDelivery(itemID, quantity)
    Plan.Notify(GAM.L["WF_UNCONFIRMED_CLEARED"])
    GAM.QuickBuy.RefreshPresentation()
end

-- Compare buyer attachments across inbox updates. This also handles bulk mail
-- addons and success events without an item ID, without relying on post-hooks
-- still being able to read an attachment that has already disappeared.
local function ObserveInbox()
    if not mailbox or not (GetInboxNumItems and GetInboxInvoiceInfo and GetInboxItem) then return end
    local totals = {}
    for index = 1, GetInboxNumItems() do
        if GetInboxInvoiceInfo(index) == "buyer" then
            for slot = 1, (ATTACHMENTS_MAX_RECEIVE or 16) do
                local _, id, _, count = GetInboxItem(index, slot)
                if id and count and count > 0 and Plan.GetData().incoming[id] then
                    totals[id] = (totals[id] or 0) + count
                    arrivals[id] = arrivals[id] or {before = Plan.Count(id), removed = 0, taking = 0}
                end
            end
        end
    end
    for id, previous in pairs(observed or {}) do
        local receipt = arrivals[id]
        if receipt then
            local gone = math.max(0, previous - (totals[id] or 0))
            receipt.removed = receipt.removed + gone
            receipt.taking = math.max(0, receipt.taking - gone)
        end
    end
    observed = totals
end

-- Closing the mailbox stops the inbox updates, so ReconcileInbox then also accepts
-- what was being taken: never more than the inbox last held.
local function CloseInbox()
    for id, held in pairs(observed or {}) do
        local receipt = arrivals[id]
        if receipt then receipt.taking = math.min(receipt.taking, held) end
    end
    observed = nil
    -- What has not reached the bags by then was not taken (they were full).
    C_Timer.After(DELIVERY_GRACE_SECONDS, function()
        if not mailbox then arrivals = {} end
    end)
end

local function ReconcileInbox()
    for id, receipt in pairs(arrivals) do
        local incoming = Plan.GetData().incoming[id]
        local taken = receipt.removed + (mailbox and 0 or receipt.taking)
        local count = incoming and math.min(incoming.quantity, taken,
            math.max(0, Plan.Count(id) - receipt.before)) or 0
        if count > 0 then
            Plan.ConfirmDelivery(id, count)
            if Plan.GetData().incoming[id] then
                local fromRemoved = math.min(count, receipt.removed)
                arrivals[id] = {before = receipt.before + count, removed = receipt.removed - fromRemoved,
                    taking = receipt.taking - (count - fromRemoved)}
            end
        end
    end
end

local function Collect(mailIndex, attachment)
    if not (GetInboxInvoiceInfo and GetInboxItem) or GetInboxInvoiceInfo(mailIndex) ~= "buyer" then return end
    for slot = attachment or 1, attachment or (ATTACHMENTS_MAX_RECEIVE or 16) do
        local _, itemID, _, quantity = GetInboxItem(mailIndex, slot)
        if itemID and quantity and quantity > 0 and Plan.GetData().incoming[itemID] then
            -- Only one ambiguous/in-flight attachment per item is tracked. A
            -- bulk collector can fall back to explicit confirmation in Shopping.
            if observed then
                local receipt = arrivals[itemID]
                if receipt then receipt.taking = receipt.taking + quantity end
            elseif not receipts[itemID] then
                receipts[itemID] = {quantity = quantity, before = Plan.Count(itemID)}
            else
                receipts[itemID].ambiguous = true
            end
        end
    end
end

function Plan.OnMailEvent(event, itemID)
    if event == "MAIL_SHOW" then mailbox = true; observed = nil; arrivals = {}; ObserveInbox() end
    if event == "MAIL_INBOX_UPDATE" then ObserveInbox() end
    if event == "MAIL_INBOX_UPDATE" or event == "BAG_UPDATE_DELAYED" then ReconcileInbox() end
    if event == "MAIL_CLOSED" then mailbox = false; CloseInbox(); ReconcileInbox(); receipts = {}; return end
    if event == "MAIL_SUCCESS" and receipts[itemID] then receipts[itemID].success = true end
    if event == "MAIL_FAILED" then
        if itemID then receipts[itemID] = nil else receipts = {} end
        for id, receipt in pairs(arrivals) do
            if not itemID or id == itemID then receipt.taking = 0 end
        end
    end
    for id, receipt in pairs(receipts) do
        if receipt.success and not receipt.ambiguous and Plan.Count(id) - receipt.before >= receipt.quantity then
            receipts[id] = nil
            local incoming = Plan.GetData().incoming[id]
            if incoming then Plan.ConfirmDelivery(id, math.min(incoming.quantity, receipt.quantity)) end
        end
    end
end

function Plan.InitMail()
    if installed then return end
    installed = true
    local frame = CreateFrame("Frame")
    for _, event in ipairs({"MAIL_SHOW", "MAIL_INBOX_UPDATE", "MAIL_SUCCESS", "MAIL_FAILED", "MAIL_CLOSED", "BAG_UPDATE_DELAYED"}) do frame:RegisterEvent(event) end
    frame:SetScript("OnEvent", function(_, event, itemID) Plan.OnMailEvent(event, itemID) end)
    -- Hooks run inside the hooked call: an error must not reach Blizzard's
    -- mail code or a mail addon collecting the inbox.
    if hooksecurefunc then
        if TakeInboxItem then
            hooksecurefunc("TakeInboxItem", function(index, slot) GAM.Log.Try("Craft Queue mail", Collect, index, slot) end)
        end
        if AutoLootMailItem then
            hooksecurefunc("AutoLootMailItem", function(index) GAM.Log.Try("Craft Queue mail", Collect, index) end)
        end
    end
end

-- Track buyer mail from login, not from the first time the queue UI is built.
-- Otherwise purchases collected before opening GAM are never subtracted from
-- incoming and the queue counts them twice (bags + incoming).
if type(CreateFrame) == "function" then
    local login = CreateFrame("Frame")
    if login and login.RegisterEvent and login.SetScript then
        login:RegisterEvent("PLAYER_LOGIN")
        login:SetScript("OnEvent", function()
            if GAM.db then Plan.InitMail() end
        end)
    end
end
