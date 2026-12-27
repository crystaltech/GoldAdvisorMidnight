-- GoldAdvisor_Forever/AltMail.lua
-- Sends items from this character's bags to your other characters: first what the
-- other one's Craft Queue still has to buy, as far as this one's queue can spare it.
-- One press sends one mail, without gold or a price.
-- Module: GAM.AltMail

local ADDON_NAME, GAM = ...
local AltMail = {}
GAM.AltMail = AltMail

local RESPONSE_SECONDS = 10

local session = {
    open = false,      -- a mailbox is open
    recipient = nil,   -- the character picked on the page (GUID)
    edits = {},        -- [GUID][itemID] = { on, qty }, until the mailbox is closed
    pending = nil,     -- the mail being made or sent
    closing = nil,     -- one sent just before the mailbox closed: only watched until it has left
    message = nil,
}
AltMail.session = session

local function L(key, ...) return string.format(GAM.L[key], ...) end
local function ItemName(itemID) return C_Item.GetItemNameByID(itemID) or ("item:" .. itemID) end
local function MaxStacks() return ATTACHMENTS_MAX_SEND or 12 end

local function Notify(message)
    session.message = message
    GAM.Posting.Changed()
end

-- ===== What can be sent =====

-- Items you ticked for a character yourself: ticked again next time.
-- db.altMailItems[sender][recipient][itemID] = true
local function UsualItems(recipient)
    local all, own = GAM.db.altMailItems, UnitGUID("player")
    all[own] = all[own] or {}
    all[own][recipient] = all[own][recipient] or {}
    return all[own][recipient]
end

-- What this character can mail: [itemID] = { have, stacks = { { bag, slot, count } } }.
local function Mailable()
    local items = {}
    for bag = 0, (NUM_TOTAL_EQUIPPED_BAG_SLOTS or 5) do
        for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            if info and not info.isBound and not info.isLocked and GAM.OtherCharacters.IsStrategyItem(info.itemID) then
                local item = items[info.itemID] or { have = 0, stacks = {} }
                items[info.itemID] = item
                item.have = item.have + info.stackCount
                item.stacks[#item.stacks + 1] = { bag = bag, slot = slot, count = info.stackCount }
            end
        end
    end
    return items
end

-- The rows for one character: { itemID, have, free (not reserved by this character's
-- queue), need (what the other queue still has to get), qty, on, stacks }.
function AltMail.Rows(recipient)
    local rows = {}
    local reserved = GAM.CraftPlan.Project().reserved or {}
    local needs, usual = GAM.OtherCharacters.StillNeeds(recipient), UsualItems(recipient)
    local edits = session.edits[recipient] or {}
    for itemID, item in pairs(Mailable()) do
        local row = { itemID = itemID, have = item.have, stacks = item.stacks, need = needs[itemID] or 0,
            free = math.max(0, item.have - (reserved[itemID] or 0)), usual = usual[itemID] }
        local suggested = math.min(row.free, row.need)
        if row.need == 0 and row.usual then suggested = row.free end
        local edit = edits[itemID] or {}
        row.on = suggested > 0
        if edit.on ~= nil then row.on = edit.on end
        row.qty = math.min(item.have, edit.qty or (suggested > 0 and suggested) or (row.free > 0 and row.free) or item.have)
        rows[#rows + 1] = row
    end
    table.sort(rows, function(a, b)
        local first, second = a.need > 0 and 2 or a.usual and 1 or 0, b.need > 0 and 2 or b.usual and 1 or 0
        if first ~= second then return first > second end
        local nameA, nameB = ItemName(a.itemID), ItemName(b.itemID)
        if nameA ~= nameB then return nameA < nameB end
        return a.itemID < b.itemID
    end)
    return rows
end

-- What each other character's queue needs and this one can spare, less what you unticked:
-- { key, name, items = { { itemID, qty } } }, most items first.
function AltMail.Wanted()
    local list = {}
    for _, key in ipairs(GAM.OtherCharacters.Keys()) do
        if next(GAM.OtherCharacters.StillNeeds(key)) then
            local items = {}
            for _, row in ipairs(AltMail.Rows(key)) do
                local qty = row.on and math.min(row.free, row.need) or 0
                if qty > 0 then items[#items + 1] = { itemID = row.itemID, qty = qty } end
            end
            if #items > 0 then list[#list + 1] = { key = key, name = GAM.OtherCharacters.Name(key), items = items } end
        end
    end
    table.sort(list, function(a, b)
        if #a.items ~= #b.items then return #a.items > #b.items end
        return a.name < b.name
    end)
    return list
end

-- The character shown: the one picked, else one whose queue needs something you can
-- spare, else the last one played. nil when there is no other character.
function AltMail.Recipient()
    local keys = GAM.OtherCharacters.Keys()
    for _, key in ipairs(keys) do if key == session.recipient then return key end end
    local wanted = AltMail.Wanted()[1]
    if wanted then return wanted.key end
    table.sort(keys, function(a, b) return GAM.OtherCharacters.LastPlayed(a) > GAM.OtherCharacters.LastPlayed(b) end)
    return keys[1]
end

-- While a mail is being sent nothing can be changed: the page shows what is going.
function AltMail.SetRecipient(key)
    if not AltMail.IsBusy() then session.recipient, session.message = key, nil end
    GAM.Posting.Changed()
end

function AltMail.SetEdit(recipient, itemID, field, value)
    if AltMail.IsBusy() then GAM.Posting.Changed() return end
    session.edits[recipient] = session.edits[recipient] or {}
    local edits = session.edits[recipient]
    edits[itemID] = edits[itemID] or {}
    edits[itemID][field] = value
    if field == "on" and not value then UsualItems(recipient)[itemID] = nil end
    -- What is sent stays what is shown: another pick must not change it.
    session.recipient = recipient
    GAM.Posting.Changed()
end

-- ===== Making a mail =====

-- The stacks of one mail: { parts = { { itemID, bag, slot, count, split } }, items =
-- { [itemID] = units }, wanted (units ticked), needs, asSuggested ([itemID] = true when
-- that is all the other queue needs and this one can spare), more (some of it has to
-- wait for another mail) }. A part marked split is taken out of a bigger stack first.
function AltMail.PlanMail(rows)
    local plan = { parts = {}, items = {}, wanted = {}, needs = {}, asSuggested = {}, more = false }
    local function Add(row, stack, count, split)
        plan.parts[#plan.parts + 1] = { itemID = row.itemID, bag = stack.bag, slot = stack.slot, count = count, split = split }
        plan.items[row.itemID] = (plan.items[row.itemID] or 0) + count
        plan.wanted[row.itemID], plan.needs[row.itemID] = row.qty, row.need
        plan.asSuggested[row.itemID] = row.need > 0 and row.qty >= math.min(row.free, row.need)
    end
    for _, row in ipairs(rows) do
        if row.on and row.qty > 0 then
            table.sort(row.stacks, function(a, b)
                if a.count ~= b.count then return a.count > b.count end
                if a.bag ~= b.bag then return a.bag < b.bag end
                return a.slot < b.slot
            end)
            local left, bigger = row.qty, nil
            for _, stack in ipairs(row.stacks) do
                if stack.count > left then
                    bigger = stack   -- the smallest one so far
                elseif left > 0 and #plan.parts < MaxStacks() then
                    Add(row, stack, stack.count)
                    left = left - stack.count
                end
            end
            if left > 0 and bigger and #plan.parts < MaxStacks() then
                Add(row, bigger, left, true)
                left = 0
            end
            if left > 0 then plan.more = true end
        end
    end
    return plan
end

-- An empty slot of an ordinary bag (not one that only takes herbs, for example).
local function EmptySlot()
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        local free, family = C_Container.GetContainerNumFreeSlots(bag)
        if (free or 0) > 0 and (family or 0) == 0 then
            for slot = 1, C_Container.GetContainerNumSlots(bag) do
                if not C_Container.GetContainerItemInfo(bag, slot) then return bag, slot end
            end
        end
    end
end

local function HasAttachments()
    for index = 1, MaxStacks() do if HasSendMailItem(index) then return true end end
    return false
end

-- Why a mail cannot be made right now: something on the cursor, or a mail the player
-- is writing, which stays as it is. nil when it can.
local function Occupied()
    if CursorHasItem() then return L("AM_CURSOR") end
    if HasAttachments() or SendMailNameEditBox:GetText() ~= "" or SendMailBodyEditBox:GetText() ~= "" then
        return L("AM_TAB_IN_USE")
    end
end

-- Puts everything on the Send Mail tab back into the bags.
local function ClearAttachments()
    ClearCursor()
    for index = 1, MaxStacks() do
        if HasSendMailItem(index) then ClickSendMailItemButton(index, true) end
    end
end

local function Fail(message)
    session.pending = nil
    Notify(message)
    return false
end

local OnSent
local sending = false   -- inside GAF's own SendMail call

-- Whether every stack of a mail has left the bags. Looks for the very stacks that were
-- attached: others of the same item may come and go meanwhile.
local function HasLeft(plan)
    for _, part in ipairs(plan.parts) do
        local location = ItemLocation:CreateFromBagAndSlot(part.bag, part.slot)
        local inSlot = C_Item.DoesItemExist(location) and C_Item.GetItemGUID(location) == part.guid
        if inSlot or C_Item.IsItemGUIDInInventory(part.guid) then return false end
    end
    return true
end

-- The game answers a send with an event. Without one in time, the bags tell whether the
-- mail went, so that it is not sent twice.
local function WaitForAnswer(plan)
    C_Timer.After(RESPONSE_SECONDS, function()
        if session.pending ~= plan then return end
        if HasLeft(plan) then OnSent(plan) return end
        if plan.asked then return end   -- the game's own question may still be on screen
        ClearAttachments()
        Fail(L("AM_NO_RESPONSE"))
    end)
end

-- Records a mail that was on its way when the mailbox closed, once it has left the bags.
local function SettleClosing()
    local plan = session.closing
    if plan and HasLeft(plan) then
        session.closing = nil
        OnSent(plan)
    end
end

local function InBag(part)
    local info = C_Container.GetContainerItemInfo(part.bag, part.slot)
    return info and info.itemID == part.itemID and info.stackCount == part.count and not info.isLocked
end

local function Subject(plan)
    local first = plan.parts[1].itemID
    local text = ItemName(first) .. " x" .. plan.items[first]
    local others = 0
    for itemID in pairs(plan.items) do if itemID ~= first then others = others + 1 end end
    return others > 0 and L("AM_SUBJECT_MORE", text, others) or text
end

local function AttachAndSend(plan)
    local occupied = Occupied()   -- the player had time to change it during a split
    if occupied then return Fail(occupied) end
    for _, part in ipairs(plan.parts) do
        if not InBag(part) then return Fail(L("AM_BAGS_CHANGED")) end
    end
    for index, part in ipairs(plan.parts) do
        C_Container.PickupContainerItem(part.bag, part.slot)
        ClickSendMailItemButton(index)
        if CursorHasItem() or not HasSendMailItem(index) then
            ClearAttachments()
            session.pending = nil
            AltMail.SetEdit(plan.recipient, part.itemID, "on", false)
            return Fail(L("AM_REFUSED", ItemName(part.itemID)))
        end
    end
    local postage = GetSendMailPrice()
    if postage > GetMoney() then
        ClearAttachments()
        return Fail(L("AM_NO_MONEY", GAM.Pricing.FormatPrice(postage)))
    end
    SetSendMailCOD(0); SetSendMailMoney(0)
    for _, part in ipairs(plan.parts) do
        part.guid = C_Item.GetItemGUID(ItemLocation:CreateFromBagAndSlot(part.bag, part.slot))
    end
    plan.sent = true
    WaitForAnswer(plan)
    sending = true
    SendMail(plan.name, Subject(plan), "")
    sending = false
    return true
end

-- Splits one stack at a time, each once the bags show the one before, then sends.
local function NextStep(plan)
    for _, part in ipairs(plan.parts) do
        if part.split == "moving" then
            if not InBag(part) then return false end
            part.split = nil
        elseif part.split then
            if CursorHasItem() then return Fail(L("AM_CURSOR")) end
            local bag, slot = EmptySlot()
            if not bag then return Fail(L("AM_NO_SLOT")) end
            C_Container.SplitContainerItem(part.bag, part.slot, part.count)
            C_Container.PickupContainerItem(bag, slot)
            part.bag, part.slot, part.split = bag, slot, "moving"
            C_Timer.After(RESPONSE_SECONDS, function()
                if session.pending == plan and part.split then ClearCursor(); Fail(L("AM_BAGS_CHANGED")) end
            end)
            return true
        end
    end
    return AttachAndSend(plan)
end

-- Moving items fires the same events that continue a mail, so only one step runs at a time.
local function Continue()
    local plan = session.pending
    if not plan or plan.sent or plan.working then return false end
    plan.working = true
    local started = NextStep(plan)
    plan.working = nil
    return started
end

-- While the game asks the player to confirm the mail, the button stays usable: saying
-- no there tells addons nothing.
function AltMail.IsBusy() return session.pending ~= nil and not session.pending.asked end

-- The page's button: one press, one mail.
function AltMail.Send()
    if AltMail.IsBusy() then return false end
    if session.pending then   -- the player said no to the game's question: start over
        ClearAttachments()
        if HasAttachments() then return false end   -- or yes, and the mail is on its way
        session.pending = nil
    end
    SettleClosing()
    if not session.open then return Fail(L("AM_OPEN_MAILBOX")) end
    local occupied = Occupied()
    if occupied then return Fail(occupied) end
    local recipient = AltMail.Recipient()
    if not recipient then return false end
    local plan = AltMail.PlanMail(AltMail.Rows(recipient))
    plan.recipient, plan.name = recipient, GAM.OtherCharacters.Name(recipient)
    session.message = nil
    if #plan.parts == 0 then return Fail(L("AM_NOTHING_TICKED")) end
    session.recipient, session.pending = recipient, plan
    local started = Continue()
    GAM.Posting.Changed()
    return started
end

function OnSent(plan)
    if session.pending == plan then session.pending = nil end
    -- One recorded after the mailbox closed changes nothing on the page of the next visit.
    local edits, units = not plan.closed and session.edits[plan.recipient] or {}, 0
    if not plan.closed then session.edits[plan.recipient] = edits end
    local usual = UsualItems(plan.recipient)
    for itemID, sent in pairs(plan.items) do
        units = units + sent
        -- The rest of a big amount goes with the next mail. An item sent as suggested is
        -- ticked again if more of it turns up; any other is done for this visit.
        local left = plan.wanted[itemID] - sent
        if left > 0 then edits[itemID] = { on = true, qty = left }
        elseif plan.asSuggested[itemID] then edits[itemID] = nil
        else edits[itemID] = { on = false } end
        if plan.needs[itemID] == 0 then usual[itemID] = true end
    end
    GAM.OtherCharacters.AddSent(plan.recipient, plan.items)
    Notify(L("AM_SENT", units, plan.name))
end

function AltMail.IsMailboxOpen() return session.open end

function AltMail.OnEvent(event, itemID)
    local plan = session.pending
    if event == "MAIL_SHOW" then
        -- What was picked before opening the mailbox stays.
        session.open, session.message = true, nil
    elseif event == "MAIL_CLOSED" then
        session.open, session.edits, session.pending = false, {}, nil
        if plan and plan.sent then
            plan.closed, session.closing = true, plan
            C_Timer.After(RESPONSE_SECONDS, function()
                SettleClosing()
                if session.closing == plan then session.closing = nil end
            end)
        end
    elseif event == "BAG_UPDATE_DELAYED" or event == "ITEM_LOCK_CHANGED" then
        SettleClosing()
        Continue()
        return
    elseif not (plan and plan.sent) then
        return   -- a mail of the player's own
    elseif event == "MAIL_SEND_SUCCESS" then
        OnSent(plan)
        return
    elseif event == "SECURE_TRANSFER_CONFIRM_SEND_MAIL" then
        plan.asked = true
        session.message = L("AM_CONFIRM")
    elseif event == "MAIL_FAILED" then
        if itemID then return end   -- taking an item out of a mail failed, not this one
        ClearAttachments()
        Fail(L("AM_FAILED"))
        return
    end
    GAM.Posting.Changed()
end

function AltMail.Init()
    if AltMail.frame then return end
    local frame = CreateFrame("Frame")
    for _, event in ipairs({ "MAIL_SHOW", "MAIL_CLOSED", "MAIL_SEND_SUCCESS", "MAIL_FAILED", "BAG_UPDATE_DELAYED",
        "ITEM_LOCK_CHANGED", "SECURE_TRANSFER_CONFIRM_SEND_MAIL" }) do
        frame:RegisterEvent(event)
    end
    frame:SetScript("OnEvent", function(_, event, ...) GAM.Log.Try("Mail to your characters", AltMail.OnEvent, event, ...) end)
    -- A mail the player sends after saying no to the game's question: its answer is not GAF's.
    hooksecurefunc("SendMail", function()
        if not sending and session.pending and session.pending.asked then session.pending = nil end
    end)
    AltMail.frame = frame
end
