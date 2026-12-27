-- GoldAdvisor_Forever/HistoryCapture.lua
-- Records posts, cancels, purchases, collected Auction House mail and crafts
-- sold to a vendor into the crafting history, whichever addon or window the player uses.
-- Blizzard's own functions are hooked (hooksecurefunc runs after them and
-- cannot change them), so nothing has to be guessed afterwards from auction
-- lists or inbox reads.
-- Module: GAM.HistoryCapture

local ADDON_NAME, GAM = ...
local Capture = {}
GAM.HistoryCapture = Capture

local CONFIRM_SECONDS = 10   -- a post, cancel, purchase or vendor sale not confirmed by then failed
local UNDO_SECONDS = 2       -- an error this soon after a collect or vendor buy means it failed
local MAIL_DAYS = 30
local LEGACY_DAYS = 31
local DISENCHANT_SPELL = GAM.Disenchant.SPELL
local NEW_MAIL_SECONDS = 5   -- a mail this much newer than the last read's newest has just arrived

local state = { quote = nil, buying = nil, recorded = {}, collected = {}, held = {}, newest = {}, inboxCount = 0,
    selling = {}, buyingBack = {}, lootVendored = {} }
Capture.state = state

local function Clock() return GetTime and GetTime() or 0 end
local function Now() return (GetServerTime and GetServerTime()) or (time and time()) or 0 end
local function History() return GAM.CraftHistory end
local function Debug(...)
    if GAM.Log and GAM.Log.Debug then GAM.Log.Debug(...) end
end

-- ===== What is recorded =====

-- Items a GAM strategy makes, queue outputs and anything posted before.
local trackedCache, trackedAt
function Capture.IsOutput(itemID)
    local posting = GAM.Posting
    if not (itemID and posting) then return false end
    if posting.OutputIndex and posting.OutputIndex()[itemID] then return true end
    if not trackedCache or Clock() - trackedAt > 5 then
        trackedCache = posting.TrackedItems and posting.TrackedItems() or {}
        trackedAt = Clock()
    end
    return trackedCache[itemID] ~= nil
end

-- Materials: anything the queue is short of (with each plan's need, so the
-- purchase counts toward those plans) or any strategy reagent.
function Capture.MaterialNeeds(itemID)
    local plan = GAM.CraftPlan
    if itemID and plan and plan.Project then
        local ok, projection = pcall(plan.Project)
        for _, entry in ipairs(ok and type(projection) == "table" and projection.buys or {}) do
            if entry.itemID == itemID then return true, entry.plans end
        end
    end
    local posting = GAM.Posting
    return (itemID and posting and posting.ReagentIndex and posting.ReagentIndex()[itemID]) and true or false, nil
end

-- A record that a following error message can still undo (only what this
-- call added: the line may have merged with an earlier one).
-- restore: puts back what the record used up, when the game refused it.
local function Remember(event, added, restore)
    if event then
        state.recorded[#state.recorded + 1] = { kind = event.kind, event = event, added = added, restore = restore, at = Clock() }
    end
    return event
end

-- ===== Posts =====

local function ItemAt(location)
    if not (location and C_Item and C_Item.GetItemID) then return nil end
    local ok, itemID = pcall(C_Item.GetItemID, location)
    return ok and itemID or nil
end

local function Deposit(location, itemID, durationEnum, qty, isItem)
    local api = C_AuctionHouse
    local calculate = api and (isItem and api.CalculateItemDeposit or api.CalculateCommodityDeposit)
    if not calculate then return 0 end
    local ok, value = pcall(calculate, isItem and location or itemID, durationEnum, qty)
    return ok and tonumber(value) or 0
end

-- Posts and cancels wait here (saved: a /reload keeps them) until they are
-- settled. A confirmation settles one when it cannot be mistaken (only one
-- is waiting); otherwise, and when confirmations are lost, late or doubled,
-- the auction list settles them: a new auction matches its waiting post by
-- item, quantity and price, and a waiting cancel is recorded once its
-- auction is gone (unless it sold).
local PAIR_SECONDS = 60        -- a confirmation this late can still settle the only waiting one
local KEEP_SECONDS = 2 * 86400 -- waiting ones are kept until the next visits can settle them
local QUICK_SALE_SECONDS = 900 -- a post never seen in the list after this sold at once

local function Waiting(kind)
    local store = History() and History().Store()
    if not store then return {} end
    store.waiting = store.waiting or {}
    local list, now, kept = store.waiting[kind] or {}, Now(), {}
    for _, entry in ipairs(list) do
        if now - (entry.t or 0) < KEEP_SECONDS and not (entry.skip and now - entry.t > PAIR_SECONDS) then
            kept[#kept + 1] = entry
        end
    end
    store.waiting[kind] = kept
    return kept
end
Capture.Waiting = Waiting

local function Remove(list, entry)
    for index, other in ipairs(list) do if other == entry then table.remove(list, index); return end end
end

-- The only entry waiting recently, or nil when there are none or several.
local function OnlyRecent(list)
    local found, now = nil, Now()
    for _, entry in ipairs(list) do
        if now - entry.t <= PAIR_SECONDS then
            if found then return nil end
            found = entry
        end
    end
    return found
end

local function PostRecorded(auctionID)
    if not auctionID then return false end
    local events = History().Events({ kind = "post", since = Now() - 3 * 86400 })
    for index = #events, 1, -1 do if events[index].auctionID == auctionID then return true end end
    return false
end

local function RecordPost(post, auctionID)
    if auctionID and PostRecorded(auctionID) then return end
    History().Record("post", { itemID = post.itemID, qty = post.qty, copper = post.deposit,
        unitPrice = post.unitPrice, duration = post.duration, othersAtPrice = post.othersAtPrice,
        postedLocal = post.postedLocal, auctionID = auctionID, source = post.source, t = post.t,
        itemSuffix = post.itemSuffix, name = post.name })
end

local function OnPostCall(isItem, location, durationEnum, qty, price, buyout)
    local itemID = ItemAt(location)
    qty = tonumber(qty)
    local unit = tonumber(isItem and buyout or price)
    local list = Waiting("posts")
    -- Untracked posts wait too, so a confirmation is never paired with the wrong one.
    if not (itemID and qty and qty > 0 and unit and Capture.IsOutput(itemID)) then
        list[#list + 1] = { skip = true, t = Now() }
        return
    end
    local posting, model = GAM.Posting, GAM.PostingModel
    local own = posting and posting.session.pending
    local suffix = isItem and GAM.Gear.SuffixAt(location) or 0
    if suffix == 0 then suffix = nil end
    local _, _, prices
    if posting and posting.Listing then _, _, prices = posting.Listing(itemID, GAM.Gear.LevelAt(location, itemID), suffix) end
    list[#list + 1] = {
        itemID = itemID, qty = qty, unitPrice = unit, duration = model and model.DURATION_HOURS[durationEnum], t = Now(),
        postedLocal = time and time() or nil,
        deposit = Deposit(location, itemID, durationEnum, qty, isItem),
        othersAtPrice = prices and model and model.OthersAtPrice(prices, unit) or nil,
        source = not (own and own.kind == "post" and own.itemID == itemID) and "other" or nil,
        itemSuffix = suffix, name = suffix and GAM.Gear.VersionName(suffix, C_Item.GetItemLink(location)),
    }
end

function Capture.OnAuctionCreated(auctionID)
    local list = Waiting("posts")
    local post = OnlyRecent(list)
    Debug("History post confirmed: auctionID=%s item=%s", tostring(auctionID), tostring(post and post.itemID))
    if not History() or (auctionID and PostRecorded(auctionID)) then return end
    if post then
        Remove(list, post)
        if not post.skip then RecordPost(post, auctionID) end
    end
    -- Otherwise the next auction-list read settles it.
end

local function FindOwned(auctionID)
    local posting = GAM.Posting
    for _, auction in ipairs(posting and posting.session.auctions or {}) do
        if auction.auctionID == auctionID then return auction.itemID, auction.qty, auction.deposit, auction.itemSuffix end
    end
    local api = C_AuctionHouse
    for index = 1, api and api.GetNumOwnedAuctions and api.GetNumOwnedAuctions() or 0 do
        local ok, info = pcall(api.GetOwnedAuctionInfo, index)
        if ok and info and info.auctionID == auctionID and info.status == 0 then
            return info.itemKey and info.itemKey.itemID, info.quantity, nil, info.itemKey and info.itemKey.itemSuffix
        end
    end
end

local function OnCancelCall(auctionID)
    local list = Waiting("cancels")
    local itemID, qty, deposit, itemSuffix = FindOwned(auctionID)
    if not (itemID and qty and Capture.IsOutput(itemID)) then
        list[#list + 1] = { skip = true, t = Now() }
        return
    end
    deposit = deposit or GAM.Posting.AuctionDeposit(auctionID, itemID, qty)
    local api = C_AuctionHouse
    local ok, cost = false, nil
    if api and api.GetCancelCost then ok, cost = pcall(api.GetCancelCost, auctionID) end
    Debug("History cancel sent: auctionID=%s deposit=%s cancelCost=%s", tostring(auctionID), tostring(deposit),
        tostring(ok and cost or nil))
    list[#list + 1] = { auctionID = auctionID, itemID = itemID, itemSuffix = itemSuffix, qty = qty,
        deposit = deposit, t = Now() }
end

function Capture.OnAuctionCancelled()
    local list = Waiting("cancels")
    -- The game also fires this for auctions GAM did not cancel: nothing to do.
    if #list == 0 then return end
    local target = OnlyRecent(list)
    Debug("History cancel confirmed: auctionID=%s", tostring(target and target.auctionID))
    if not target then return end   -- several waiting: the auction list settles them
    Remove(list, target)
    if not target.skip and GAM.Posting and GAM.Posting.RecordCancel then GAM.Posting.RecordCancel(target) end
end

-- Called after every complete read of the player's auctions.
-- active: { {auctionID, itemID, qty, price} } still listed; sold: {[auctionID]=units sold}.
function Capture.Settle(active, sold)
    if not History() then return end
    local listed = {}
    for _, auction in ipairs(active or {}) do listed[auction.auctionID] = auction end
    -- New auctions: match the oldest waiting post of the same item, quantity and price.
    local posts, now = Waiting("posts"), Now()
    for _, auction in ipairs(active or {}) do
        if not PostRecorded(auction.auctionID) then
            for _, post in ipairs(posts) do
                if not post.skip and post.itemID == auction.itemID and post.qty == auction.qty
                        and post.unitPrice == auction.price and GAM.Gear.SuffixFits(post.itemSuffix, auction.itemSuffix) then
                    RecordPost(post, auction.auctionID)
                    Remove(posts, post)
                    break
                end
            end
        end
    end
    -- Posts never seen in the list: they sold (or were cancelled) at once.
    for index = #posts, 1, -1 do
        local post = posts[index]
        if not post.skip and now - post.t > QUICK_SALE_SECONDS then
            RecordPost(post, nil)
            table.remove(posts, index)
        end
    end
    -- Waiting cancels whose auction is gone were cancelled, less any part of
    -- it that sold first (a commodity auction sells in parts); one whose
    -- auction is still listed a minute later failed.
    local cancels = Waiting("cancels")
    for index = #cancels, 1, -1 do
        local cancel = cancels[index]
        if not cancel.skip and listed[cancel.auctionID] and now - cancel.t > PAIR_SECONDS then
            table.remove(cancels, index)
        elseif not cancel.skip and not listed[cancel.auctionID] and now - cancel.t >= 2 then
            table.remove(cancels, index)
            local left = cancel.qty - (sold and tonumber(sold[cancel.auctionID]) or 0)
            if left > 0 and GAM.Posting and GAM.Posting.RecordCancel then
                if left < cancel.qty then
                    cancel.deposit = math.floor((cancel.deposit or 0) * left / cancel.qty)
                    cancel.qty = left
                end
                GAM.Posting.RecordCancel(cancel)
            end
        end
    end
end

-- ===== Purchases =====

local function OnStartPurchase(itemID, qty)
    state.quote = { itemID = tonumber(itemID), qty = tonumber(qty) }
end

function Capture.OnPriceUpdated(_, totalPrice)
    if state.quote then state.quote.total = tonumber(totalPrice) end
end

local function OnConfirmPurchase(itemID, qty)
    state.answerIsLate = false   -- also when the answer to this one comes without a name
    local quote = state.quote
    itemID, qty = tonumber(itemID), tonumber(qty)
    if not (quote and quote.itemID == itemID and qty and qty > 0) then return end
    -- Quick Buy notes its own purchases, with the plans it bought for.
    if GAM.quickBuyConfirming then state.buying = nil; return end
    local material, needs = Capture.MaterialNeeds(itemID)
    -- Unknown when another addon confirms before this file has seen the price event.
    local total = quote.total
    if total and quote.qty ~= qty then total = math.floor(total * qty / math.max(1, quote.qty or qty)) end
    state.buying = { itemID = itemID, qty = qty, total = total, material = material, needs = needs, at = Clock() }
end

function Capture.OnPurchaseResult(succeeded)
    if succeeded and state.answerIsLate then return end
    local buying = state.buying
    state.buying, state.quote = nil, nil
    if not (succeeded and buying) or Clock() - buying.at > CONFIRM_SECONDS * 3 then return end
    GAM.AHScan.TakeBought(buying.itemID, buying.qty)
    if not (buying.material and History()) then return end
    Capture.ExpectPurchase(buying.itemID, buying.qty, buying.total, buying.needs)
end

-- Auction House purchases are recorded when their "Auction won" mail is
-- collected, at the price on the invoice: the price event does not say
-- which item it is for, and a late one can belong to an earlier quote.
-- Until then the purchase waits here (saved, so a /reload keeps it) with
-- the plans it was bought for.
local PENDING_DAYS = 7
local function PendingBuys()
    local store = History() and History().Store()
    if not store then return {} end
    store.pendingBuys = store.pendingBuys or {}
    local now, kept = Now(), {}
    for _, buy in ipairs(store.pendingBuys) do
        if now - (buy.t or 0) < PENDING_DAYS * 86400 and (buy.left or 0) > 0 then kept[#kept + 1] = buy end
    end
    store.pendingBuys = kept
    return kept
end
Capture.PendingBuys = PendingBuys

-- unconfirmed: the Auction House never said that it went through.
function Capture.ExpectPurchase(itemID, qty, total, plans, unconfirmed)
    itemID, qty = tonumber(itemID), math.floor(tonumber(qty) or 0)
    if not (itemID and qty > 0) then return end
    local list = PendingBuys()
    local copy
    if type(plans) == "table" then
        copy = {}
        for planID, need in pairs(plans) do copy[planID] = need end
    end
    list[#list + 1] = { itemID = itemID, qty = qty, left = qty, quote = tonumber(total), plans = copy, t = Now(),
        unconfirmed = unconfirmed }
end

-- The expected purchase a mail belongs to: the oldest of the item that was for as many
-- as the invoice says, else the oldest confirmed one, else the oldest.
local function PendingBuyFor(itemID, invoiceCount)
    local confirmed, oldest
    for _, buy in ipairs(PendingBuys()) do
        if buy.itemID == itemID then
            if buy.qty == invoiceCount then return buy end
            oldest = oldest or buy
            if not buy.unconfirmed then confirmed = confirmed or buy end
        end
    end
    return confirmed or oldest
end

-- The Auction House names the purchase that its next "succeeded" is about. When that is
-- not the one waiting now but one given up as unconfirmed, it confirms that one. The
-- scanned listings stay: a scan made since then may already lack the bought units.
function Capture.OnPurchaseNamed(itemName, quantity)
    local function IsNamed(itemID, bought)
        return itemID and bought == quantity and C_Item.GetItemNameByID(itemID) == itemName
    end
    state.answerIsLate = false
    if IsNamed(GAM.QuickBuy.GetPurchaseInProgress()) then return end
    if state.buying and IsNamed(state.buying.itemID, state.buying.qty) then return end
    for _, buy in ipairs(PendingBuys()) do
        if buy.unconfirmed and IsNamed(buy.itemID, buy.qty) then
            state.answerIsLate = true
            buy.unconfirmed = nil
            GAM.QuickBuy.DropConfirmationWarning(buy.itemID)
            GAM.CraftPlan.ConfirmPurchase(buy.itemID, buy.qty)
            return
        end
    end
end

-- Whether the current "succeeded" is about an earlier purchase, not the one waiting now.
function Capture.IsAnswerLate()
    return state.answerIsLate
end

-- The player cleared them: a later purchase of the item must not count for their plans.
function Capture.ForgetUnconfirmed(itemID)
    local list = PendingBuys()
    for index = #list, 1, -1 do
        if list[index].itemID == itemID and list[index].unconfirmed then table.remove(list, index) end
    end
end

-- A refused collect: the purchase is expected again, for the same plans. One used
-- up completely may have left the list; it goes back in front.
local function RestorePendingBuy(buy, qty, shares)
    buy.left = buy.left + qty
    for planID, share in pairs(shares or {}) do
        buy.plans[planID] = buy.plans[planID] + share
    end
    local list = PendingBuys()
    for _, pending in ipairs(list) do if pending == buy then return end end
    table.insert(list, 1, buy)
end

local function OnBuyMerchant(index, quantity)
    if GAM.quickBuyVendoring or not (GetMerchantItemID and History()) then return end
    local itemID = GetMerchantItemID(index)
    local material, needs = Capture.MaterialNeeds(itemID)
    local offer = material and GAM.VendorPrices and GAM.VendorPrices.GetMerchantOffer(itemID)
    if not (offer and offer.unitPrice > 0) then return end
    local units = tonumber(quantity) or offer.bundle
    Remember(History().RecordPurchase(itemID, units, math.floor(offer.unitPrice * units + 0.5), "vendor", needs))
end

-- ===== Crafts sold to a vendor =====

-- Units in hand that this character made to sell. More than that was looted
-- or traded, and has no crafting cost.
local function UnsoldCrafts(itemID)
    local units = 0
    for _, event in ipairs(History().Events({ itemID = itemID })) do
        if event.kind == "craft" and event.source ~= "intermediate" then units = units + event.qty
        elseif event.kind == "sold" or event.kind == "vendored" then units = units - event.qty end
    end
    local stock = GAM.Stock
    return math.max(0, units - stock.Listed(itemID) - stock.InMail(itemID) - stock.SoldInMail(itemID))
end

-- The vendor answers later: until then a sale waits here by its stack's GUID,
-- which is the same wherever the stack is moved. split: only so many of it.
local function OnSell(bag, slot, split)
    local info = C_Container.GetContainerItemInfo(bag, slot)
    if not (info and History() and GAM.ForeverVendorSell[info.itemID] and GAM.VendorPrices.IsMerchantOpen()) then return end
    local guid = C_Item.GetItemGUID(ItemLocation:CreateFromBagAndSlot(bag, slot))
    -- A second click while part of the stack is being sold does nothing in the game.
    local waiting = state.selling[guid]
    state.selling[guid] = { bag = bag, slot = slot, itemID = info.itemID, stack = info.stackCount,
        split = split or (waiting and waiting.split), at = Clock() }
end

-- Dragging: the bag slot the cursor holds an item from.
local function OnPickup(bag, slot, split)
    state.carried = CursorHasItem() and { bag = bag, slot = slot, split = split } or nil
end
local function OnSellCarried()
    local carried = state.carried
    state.carried = nil
    if carried then OnSell(carried.bag, carried.slot, carried.split) end
end

-- A stack bought back is a new one, so it is known by the item count instead.
local function OnBuyback(index)
    local itemID = C_MerchantFrame.GetBuybackItemID(index)
    local _, _, _, qty = GetBuybackItemInfo(index)
    if not (itemID and qty and History()) then return end
    Capture.OnBagsChanged()   -- sales already answered must not change the count below
    table.insert(state.buyingBack, { itemID = itemID, qty = qty, owned = C_Item.GetItemCount(itemID), at = Clock() })
end

-- The units of one finished sale or buyback must not hide or confirm a waiting buyback.
local function MoveOwned(itemID, units)
    for _, bought in ipairs(state.buyingBack) do
        if bought.itemID == itemID then bought.owned = bought.owned + units end
    end
end

local function RecordVendored(itemID, units)
    local crafted = math.min(units, UnsoldCrafts(itemID))
    state.lootVendored[itemID] = (state.lootVendored[itemID] or 0) + units - crafted
    History().Record("vendored", { itemID = itemID, qty = crafted, copper = GAM.ForeverVendorSell[itemID] * crafted })
end

-- Bought back: first the units that were not counted as crafts, then the
-- newest recorded sales.
local function TakeBack(itemID, units)
    local loot = math.min(units, state.lootVendored[itemID] or 0)
    state.lootVendored[itemID] = (state.lootVendored[itemID] or 0) - loot
    units = units - loot
    local events = History().Events({ kind = "vendored", itemID = itemID })
    for index = #events, 1, -1 do
        local event = events[index]
        local taken = math.min(units, event.qty)
        if taken <= 0 then return end
        units = units - taken
        History().Unrecord(event, { qty = taken, copper = event.copper * taken / event.qty })
    end
end

function Capture.OnBagsChanged()
    local now = Clock()
    for guid, sale in pairs(state.selling) do
        local units
        if not C_Item.IsItemGUIDInInventory(guid) then units = sale.stack
        elseif sale.split then
            local info = C_Container.GetContainerItemInfo(sale.bag, sale.slot)
            local sameStack = info and C_Item.GetItemGUID(ItemLocation:CreateFromBagAndSlot(sale.bag, sale.slot)) == guid
            if sameStack and info.stackCount <= sale.stack - sale.split then units = sale.split end
        end
        if units then
            state.selling[guid] = nil
            MoveOwned(sale.itemID, -units)
            RecordVendored(sale.itemID, units)
        elseif now - sale.at > CONFIRM_SECONDS then state.selling[guid] = nil end
    end
    for index = #state.buyingBack, 1, -1 do
        local bought = state.buyingBack[index]
        if C_Item.GetItemCount(bought.itemID) >= bought.owned + bought.qty then
            table.remove(state.buyingBack, index)
            MoveOwned(bought.itemID, bought.qty)
            TakeBack(bought.itemID, bought.qty)
        elseif now - bought.at > CONFIRM_SECONDS then table.remove(state.buyingBack, index) end
    end
end

-- ===== Collected mail =====

-- Mail read now, or as it was on the last inbox read if the client has
-- already cleared the part being collected.
local function ReadMail(index)
    local _, _, _, subject, money, _, daysLeft = GetInboxHeaderInfo(index)
    local mail = { subject = subject, money = money or 0, daysLeft = daysLeft, items = {} }
    if GetInboxInvoiceInfo then
        local invoiceType, itemName, _, bid, _, _, consignment, _, _, _, count = GetInboxInvoiceInfo(index)
        mail.invoiceType, mail.itemName, mail.bid, mail.consignment, mail.count =
            invoiceType, itemName, bid, consignment, count
    end
    for attach = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
        local _, itemID, _, qty = GetInboxItem(index, attach)
        if itemID then mail.items[attach] = { itemID = itemID, qty = qty } end
    end
    local seen = GAM.PostingMail and GAM.PostingMail.inbox and GAM.PostingMail.inbox[index]
    if seen and seen.subject == subject then
        if mail.money <= 0 then mail.money = seen.money or 0 end
        if not mail.invoiceType then
            mail.invoiceType, mail.itemName, mail.bid, mail.consignment, mail.count =
                seen.invoiceType, seen.itemName, seen.bid, seen.consignment, seen.count
        end
        for attach, item in pairs(seen.items or {}) do mail.items[attach] = mail.items[attach] or item end
    end
    return mail
end

-- What a mail holds (an item, or its gold without one). Equal mails share a key.
local function PartKey(mail, item)
    local part = item and (item.itemID .. "x" .. tostring(item.qty)) or ("gold " .. tostring(mail.money))
    return table.concat({ tostring(mail.subject), tostring(mail.bid), part }, "|")
end

-- One mail can be asked for again before the server hands it over, with inbox
-- updates in between (opening all mail does this), so a collect counts once
-- until the inbox shows the mail is empty. Of equal mails, no more are counted
-- than the inbox holds. attach: the item's place in the mail; nil for its gold.
-- Returns a function that takes the collect back, or nil for a repeat, which is
-- noted: the game refuses it separately.
local function StartCollect(kind, index, attach, key)
    -- Another addon can take a mail before we have read the inbox it is in.
    if GetInboxNumItems() ~= state.inboxCount or not state.held[key] then GAM.PostingMail.Scan() end
    local collect = state.collected[key]
    if not collect then
        collect = { waiting = 0, places = {} }
        state.collected[key] = collect
    end
    local place = index .. ":" .. (attach or "gold")
    if collect.places[place] or collect.waiting >= math.max(1, state.held[key] or 0) then
        state.recorded[#state.recorded + 1] = { kind = kind, at = Clock() }
        return nil
    end
    collect.waiting = collect.waiting + 1
    collect.places[place] = true
    return function()
        collect.waiting = collect.waiting - 1
        collect.places[place] = nil
    end
end

-- After every inbox read (PostingMail). inbox: its Auction House mails by index.
function Capture.OnInboxRead(inbox, inboxCount)
    -- held: how many of each part there are; newest: the most days any of them has
    -- left; arrived: those that came since the last read. A mail never gains days.
    local held, newest, arrived = {}, {}, {}
    local function Count(key, daysLeft)
        daysLeft = tonumber(daysLeft) or 0
        held[key] = (held[key] or 0) + 1
        newest[key] = math.max(newest[key] or 0, daysLeft)
        if daysLeft > (state.newest[key] or 0) + NEW_MAIL_SECONDS / 86400 then arrived[key] = (arrived[key] or 0) + 1 end
    end
    for _, mail in pairs(inbox) do
        if mail.invoiceType == "seller" and mail.money > 0 then Count(PartKey(mail), mail.daysLeft) end
        for _, item in pairs(mail.items or {}) do Count(PartKey(mail, item), mail.daysLeft) end
    end
    local moved = inboxCount ~= state.inboxCount or next(arrived) ~= nil
    for key, collect in pairs(state.collected) do
        local remaining = (held[key] or 0) - (arrived[key] or 0)
        collect.waiting = collect.waiting - math.max(0, (state.held[key] or 0) - remaining)
        if moved then collect.places = {} end
        if collect.waiting <= 0 or not held[key] then state.collected[key] = nil end
    end
    state.held, state.newest, state.inboxCount = held, newest, inboxCount
end

-- When the mail arrived; the Auction House sends it at the sale or expiry.
local function Arrival(daysLeft)
    return Now() - math.floor((MAIL_DAYS - (tonumber(daysLeft) or MAIL_DAYS)) * 86400)
end

-- Mail that arrived before this recording existed may already be in the
-- history (older versions recorded it when the inbox was read).
local function AlreadyRecorded(kind, itemID, qty, copper, arrival)
    local store = History() and History().Store()
    local legacy = store and store.mailLegacy
    if not (legacy and store.captureSince) then return false end
    if Now() - store.captureSince > LEGACY_DAYS * 86400 then store.mailLegacy = nil; return false end
    if arrival >= store.captureSince then return false end
    local key = table.concat({ kind, itemID, qty, copper or "" }, ":")
    local count = legacy[key] or 0
    if count <= 0 then return false end
    legacy[key] = count > 1 and count - 1 or nil
    return true
end

local function CollectSale(index)
    local mail = ReadMail(index)
    if mail.invoiceType ~= "seller" or (mail.money or 0) <= 0 or (mail.count or 0) <= 0 then return end
    local undoCollect = StartCollect("sold", index, nil, PartKey(mail))
    if not undoCollect then return end
    local names = GAM.PostingMail
    local candidates = names.TrackedByName()[names.CleanName(mail.itemName)]
    local itemID = candidates and names.MatchSoldItem(candidates, mail.count, mail.bid)
    Debug("History sale collected: %s x%s item=%s", tostring(mail.itemName), tostring(mail.count), tostring(itemID))
    if not itemID then return end
    local net, arrival = math.max(0, (mail.bid or 0) - (mail.consignment or 0)), Arrival(mail.daysLeft)
    if AlreadyRecorded("sold", itemID, mail.count, net, arrival) then return end
    local event, added = History().Record("sold", { itemID = itemID, qty = mail.count, copper = net,
        source = "mail", t = arrival })
    Remember(event, added, undoCollect)
end

local function CollectReturned(index, attach)
    local mail = ReadMail(index)
    local names = GAM.PostingMail
    if not (mail.subject and names.ExpiredName(mail.subject)) then return end
    local item = mail.items[attach]
    if not (item and (item.qty or 0) > 0 and Capture.IsOutput(item.itemID)) then return end
    local undoCollect = StartCollect("expired", index, attach, PartKey(mail, item))
    if not undoCollect then return end
    local arrival = Arrival(mail.daysLeft)
    if AlreadyRecorded("expired", item.itemID, item.qty, nil, arrival) then return end
    local posts = History().Events({ kind = "post", itemID = item.itemID })
    local event, added = History().Record("expired", { itemID = item.itemID, qty = item.qty, source = "mail", t = arrival,
        copper = math.floor(names.DepositPerUnit(posts, arrival) * item.qty) })
    Remember(event, added, undoCollect)
end

-- An "Auction won" mail: the purchase, at the invoice price, for the plans
-- it was bought for (or, with no record of it, what the queue needs now).
local function CollectBought(index, attach)
    local mail = ReadMail(index)
    if mail.invoiceType ~= "buyer" then return end
    local item = mail.items[attach]
    if not (item and (item.qty or 0) > 0) then return end
    local undoCollect = StartCollect("buy", index, attach, PartKey(mail, item))
    if not undoCollect then return end
    local count = math.max(item.qty, tonumber(mail.count) or item.qty)
    local copper = math.floor((tonumber(mail.bid) or 0) * item.qty / count + 0.5)
    local plans
    local restore = undoCollect
    local matched = PendingBuyFor(item.itemID, count)
    if matched then
        if matched.plans then
            plans = History().Allocate(math.min(item.qty, matched.left), matched.plans)
            for planID, share in pairs(plans or {}) do
                matched.plans[planID] = math.max(0, (matched.plans[planID] or 0) - share)
            end
        end
        matched.left = matched.left - item.qty
        restore = function()
            undoCollect()
            RestorePendingBuy(matched, item.qty, plans)
        end
    else
        local material, needs = Capture.MaterialNeeds(item.itemID)
        if not material then return end
        plans = History().Allocate(item.qty, needs)
    end
    Debug("History purchase collected: %s x%d for %d (%s)", tostring(mail.itemName), item.qty, copper,
        matched and "matched" or "no record")
    local event, added = History().Record("buy", { itemID = item.itemID, qty = item.qty, copper = copper,
        source = "auction", plans = plans })
    Remember(event, added, restore)
end

-- Hooks run inside the hooked call, so an error here would surface in
-- Blizzard's mail and auction code (or make GAM's own guarded post look
-- failed). Record it in the debug log instead; each part runs on its own.
local function Try(fn, ...) GAM.Log.Try("History capture", fn, ...) end

local function OnTakeItem(index, attach)
    Try(CollectReturned, index, attach)
    Try(CollectBought, index, attach)
end
local function OnAutoLoot(index)
    Try(CollectSale, index)
    for attach = 1, ATTACHMENTS_MAX_RECEIVE or 16 do
        Try(CollectReturned, index, attach)
        Try(CollectBought, index, attach)
    end
end

-- ===== Failures =====

-- Collects and vendor buys the game refused: error message -> the kinds of
-- record it can refuse. Only the latest such record is undone; mail collected
-- just before it (auto-open collects quickly) went through.
-- ERR_MAIL_DATABASE_ERROR is not one: the game also answers it for a mail that
-- was already taken, and undoing then loses a real sale. If it does refuse a
-- mail, the mail stays in the inbox and is not counted again when it is taken.
local FAILURE_KINDS = {}
local function Fails(name, kinds)
    if type(_G[name]) == "string" then FAILURE_KINDS[_G[name]] = kinds end
end
Fails("ERR_INV_FULL", { expired = true, buy = true })
Fails("ERR_BAG_FULL", { expired = true, buy = true })
Fails("ERR_ITEM_MAX_COUNT", { expired = true, buy = true })
Fails("ERR_NOT_ENOUGH_MONEY", { buy = true })
Fails("ERR_TOO_MUCH_GOLD", { sold = true })
Capture.FAILURE_KINDS = FAILURE_KINDS

function Capture.OnError(message)
    local now, recent = Clock(), {}
    for _, entry in ipairs(state.recorded) do
        if now - entry.at <= UNDO_SECONDS then recent[#recent + 1] = entry end
    end
    state.recorded = recent
    local kinds = FAILURE_KINDS[message]
    if not kinds then return end
    for index = #recent, 1, -1 do
        local entry = recent[index]
        if kinds[entry.kind] then
            table.remove(recent, index)
            if not entry.event then return end   -- a repeat: nothing was recorded for it
            History().Unrecord(entry.event, entry.added)
            if entry.restore then entry.restore() end
            Debug("History: %s of %s undone after '%s'", entry.kind, tostring(entry.event.itemID), tostring(message))
            return
        end
    end
end

-- ===== Setup =====

function Capture.OnEvent(event, ...)
    if event == "AUCTION_HOUSE_AUCTION_CREATED" then Capture.OnAuctionCreated(...)
    elseif event == "AUCTION_HOUSE_POST_WARNING" or event == "AUCTION_HOUSE_POST_ERROR" then
        -- The latest post did not go through (a warning post is sent again on confirm).
        table.remove(Waiting("posts"))
    elseif event == "AUCTION_CANCELED" then Capture.OnAuctionCancelled()
    elseif event == "COMMODITY_PRICE_UPDATED" then Capture.OnPriceUpdated(...)
    elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then Capture.OnPurchaseResult(true)
    elseif event == "COMMODITY_PURCHASE_FAILED" then Capture.OnPurchaseResult(false)
    elseif event == "UI_ERROR_MESSAGE" then Capture.OnError(select(2, ...))
    elseif event == "BAG_UPDATE_DELAYED" then Capture.OnBagsChanged()
    elseif event == "UNIT_SPELLCAST_START" then
        -- Clicking an item can also aim Disenchant at it, which uses it up.
        -- The spell is only looked at when it matters: in combat it can be secret.
        if next(state.selling) and select(3, ...) == DISENCHANT_SPELL then state.selling = {} end
    elseif event == "AUCTION_HOUSE_CLOSED" then
        state.quote, state.buying = nil, nil
    end
end

local function Hook(owner, name, handler)
    local function Guarded(...) Try(handler, ...) end
    if type(owner) == "table" and type(owner[name]) == "function" then
        hooksecurefunc(owner, name, Guarded)
    elseif owner == nil and type(_G[name]) == "function" then
        hooksecurefunc(name, Guarded)
    end
end

function Capture.Init()
    if Capture.frame or not (CreateFrame and hooksecurefunc) then return end
    local api = C_AuctionHouse
    Hook(api, "PostCommodity", function(...) OnPostCall(false, ...) end)
    Hook(api, "ConfirmPostCommodity", function(...) OnPostCall(false, ...) end)
    Hook(api, "PostItem", function(...) OnPostCall(true, ...) end)
    Hook(api, "ConfirmPostItem", function(...) OnPostCall(true, ...) end)
    Hook(api, "CancelAuction", OnCancelCall)
    Hook(api, "StartCommoditiesPurchase", OnStartPurchase)
    Hook(api, "ConfirmCommoditiesPurchase", OnConfirmPurchase)
    Hook(nil, "BuyMerchantItem", OnBuyMerchant)
    Hook(C_Container, "UseContainerItem", OnSell)
    Hook(C_Container, "PickupContainerItem", OnPickup)
    Hook(C_Container, "SplitContainerItem", OnPickup)
    Hook(nil, "PickupMerchantItem", OnSellCarried)
    Hook(nil, "SellCursorItem", OnSellCarried)
    Hook(nil, "BuybackItem", OnBuyback)
    Hook(nil, "TakeInboxMoney", CollectSale)
    Hook(nil, "TakeInboxItem", OnTakeItem)
    Hook(nil, "AutoLootMailItem", OnAutoLoot)
    local frame = CreateFrame("Frame")
    for _, event in ipairs({ "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_WARNING", "AUCTION_HOUSE_POST_ERROR",
            "AUCTION_CANCELED", "COMMODITY_PRICE_UPDATED", "COMMODITY_PURCHASE_SUCCEEDED",
            "COMMODITY_PURCHASE_FAILED", "UI_ERROR_MESSAGE", "BAG_UPDATE_DELAYED", "AUCTION_HOUSE_CLOSED" }) do
        pcall(frame.RegisterEvent, frame, event)
    end
    frame:RegisterUnitEvent("UNIT_SPELLCAST_START", "player")
    frame:SetScript("OnEvent", function(_, event, ...) Try(Capture.OnEvent, event, ...) end)
    Capture.frame = frame
end
