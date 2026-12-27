-- GoldAdvisor_Forever/OtherCharacters.lua
-- What your other characters hold of the items GAF's strategies use. Each
-- character's bags and bank are saved while it is played; its auctions and
-- mail come from Stock's last reads. Shown to the player only: a material on
-- another character still has to be sent, so it stays on the shopping list
-- and never makes a craft ready. Also what each one's Craft Queue still has to buy, and
-- what the others mailed it (AltMail).
-- Module: GAM.OtherCharacters

local ADDON_NAME, GAM = ...
local Others = {}
GAM.OtherCharacters = Others

Others.KEEP_DAYS = 60            -- characters not played for longer are left out
Others.SAVE_DELAY_SECONDS = 2    -- one save for a burst of bag changes
Others.NAMES_SHOWN = 2           -- on a Shopping row; the tooltip lists everyone
local MAIL_SECONDS = 30 * 86400  -- the game deletes Auction House mail after this long

local function Now() return (GetServerTime and GetServerTime()) or time() end

local function Characters()
    local db = GAM.db
    if not db then return {} end
    db.characterStock = db.characterStock or {}
    return db.characterStock
end

-- Items any strategy makes or uses; the strategies do not change in a session.
local itemIDs, isStrategyItem
local function StrategyItemIDs()
    if itemIDs then return itemIDs end
    local seen = {}
    itemIDs, isStrategyItem = {}, seen
    local function Add(item)
        for _, id in ipairs(item and item.itemIDs or {}) do
            if not seen[id] then seen[id] = true; itemIDs[#itemIDs + 1] = id end
        end
    end
    for _, strat in ipairs(GAM.Importer.GetAllStrats()) do
        for _, output in ipairs(strat.outputs or {}) do Add(output) end
        for _, reagent in ipairs(strat.reagents or {}) do Add(reagent) end
    end
    return itemIDs
end

function Others.IsStrategyItem(itemID)
    StrategyItemIDs()
    return isStrategyItem[itemID] == true
end

function Others.SaveOwn()
    local key = UnitGUID and UnitGUID("player")
    if not (key and GAM.db) then return end
    local held = {}
    for _, id in ipairs(StrategyItemIDs()) do
        -- Without a bank shared by the account: every character would count it.
        local count = C_Item.GetItemCount(id, true, false, true, false) or 0
        if count > 0 then held[id] = count end
    end
    local needs = {}
    for _, buy in ipairs(GAM.CraftPlan.OpenBuys()) do needs[buy.itemID] = buy.quantity end
    local last = Characters()[key] or {}
    Characters()[key] = { name = GAM.Stock.CharacterName(), faction = UnitFactionGroup("player"), held = held, at = Now(),
        needs = needs, sent = last.sent, sentAt = last.sentAt }
end

-- ===== Mail between your characters =====

function Others.Name(key) return Characters()[key] and Characters()[key].name or "?" end
function Others.LastPlayed(key) return Characters()[key] and Characters()[key].at or 0 end

-- What the others mailed to a character and it has not taken yet, per item.
function Others.Sent(key)
    local character = Characters()[key]
    if not (character and character.sent) or (character.sentAt or 0) < Now() - MAIL_SECONDS then return {} end
    return character.sent
end

function Others.OwnSent() return Others.Sent(UnitGUID("player")) end

function Others.AddSent(key, items)
    local character, sent = Characters()[key], {}
    if not character then return end
    for itemID, qty in pairs(Others.Sent(key)) do sent[itemID] = qty end
    for itemID, qty in pairs(items) do sent[itemID] = (sent[itemID] or 0) + qty end
    character.sent, character.sentAt = sent, Now()
end

-- What a character's queue still has to buy, less what is in the mail to it.
function Others.StillNeeds(key)
    local needs, sent = {}, Others.Sent(key)
    for itemID, qty in pairs(Characters()[key] and Characters()[key].needs or {}) do
        local left = qty - (sent[itemID] or 0)
        if left > 0 then needs[itemID] = left end
    end
    return needs
end

-- This character's inbox says what is really still in it from the others.
function Others.ReadInbox()
    local own = Characters()[UnitGUID("player")]
    local shown, total = GetInboxNumItems()
    -- Only part of a very full mailbox is shown: what was sent may be in the rest.
    if not own or (total or 0) > (shown or 0) then return end
    local names, sent = {}, {}
    for key, character in pairs(Characters()) do
        if character ~= own and Others.CanTradeWith(key) and character.name then names[character.name] = true end
    end
    for index = 1, shown or 0 do
        local _, _, sender = GetInboxHeaderInfo(index)
        for slot = 1, names[sender or ""] and (ATTACHMENTS_MAX_RECEIVE or 16) or 0 do
            local _, itemID, _, qty = GetInboxItem(index, slot)
            if itemID and Others.IsStrategyItem(itemID) then sent[itemID] = (sent[itemID] or 0) + (qty or 0) end
        end
    end
    own.sent, own.sentAt = next(sent) and sent or nil, Now()
end

-- Whether another character (by GUID) can send this one items: same megaserver,
-- and not known to be of the other faction.
function Others.CanTradeWith(key)
    local server = tostring(key):match("^Player%-(%d+)%-")
    if server and server ~= GAM:GetServerID() then return false end
    local character = Characters()[key]
    return not (character and character.faction and character.faction ~= UnitFactionGroup("player"))
end

-- GUIDs of the characters whose stock and sales count with this one's.
function Others.Keys()
    local keys, own, since = {}, UnitGUID and UnitGUID("player"), Now() - Others.KEEP_DAYS * 86400
    for key, character in pairs(Characters()) do
        if key ~= own and (character.at or 0) >= since and Others.CanTradeWith(key) then keys[#keys + 1] = key end
    end
    table.sort(keys)
    return keys
end

-- Units per item another character cancelled since it last opened its mailbox.
-- Its log does not grow while this one is played, so it is read once.
local cancelsByCharacter = {}
local function CancelledUnits(key, mailAt)
    local events = GAM.db.craftHistory.characters[key].events
    local cached = cancelsByCharacter[key]
    if cached and cached.events == events and cached.count == #events and cached.mailAt == mailAt then return cached.units end
    local units, since = {}, math.max(mailAt + 1, Now() - MAIL_SECONDS)
    for _, event in ipairs(GAM.CraftHistory.Events({ kind = "cancel", since = since, character = key })) do
        units[event.itemID] = (units[event.itemID] or 0) + event.qty
    end
    cancelsByCharacter[key] = { events = events, count = #events, mailAt = mailAt, units = units }
    return units
end

-- Auctions and mail as another character last saw them: units listed, and units in
-- the mailbox (read there, or sent back since). An auction that has run out since
-- stays under listed: whether it sold is not known until that character is played.
local function AuctionsAndMail(key, itemID)
    local history = GAM.db.craftHistory and GAM.db.craftHistory.characters[key]
    local stock = history and history.stock
    if not stock then return 0, 0 end
    local oldestMail, mailAt, listedAt = Now() - MAIL_SECONDS, stock.mailAt or 0, stock.listedAt or 0
    local listed, mail = 0, CancelledUnits(key, mailAt)[itemID] or 0
    if mailAt > oldestMail then mail = mail + ((stock.mail or {})[itemID] or 0) end
    if listedAt > oldestMail then mail = mail + ((stock.carried or {})[itemID] or 0) end
    for _, auction in ipairs((stock.auctions or {})[itemID] or {}) do
        -- One that ended before the last mailbox visit is already counted there, or sold.
        if (auction.at or listedAt) > oldestMail and (not auction.at or auction.at > mailAt) then
            listed = listed + auction.qty
        end
    end
    return listed, mail
end

-- Who has an item, most first: { name, qty (bags, bank and mailbox), listed (when last
-- seen), at (last played) }.
function Others.Holders(itemID)
    local list = {}
    for _, key in ipairs(Others.Keys()) do
        local character = Characters()[key]
        local listed, mail = AuctionsAndMail(key, itemID)
        local qty = (character.held[itemID] or 0) + mail + (Others.Sent(key)[itemID] or 0)
        if qty + listed > 0 then
            list[#list + 1] = { name = character.name or "?", qty = qty, listed = listed, at = character.at }
        end
    end
    table.sort(list, function(a, b)
        if a.qty ~= b.qty then return a.qty > b.qty end
        return a.name < b.name
    end)
    return list
end

-- "40 on Celaida, 5 on Mule": units that could be sent over, after those already
-- waiting in this character's mailbox; nil without any.
function Others.Summary(itemID)
    local parts, more = {}, 0
    local sent = Others.OwnSent()[itemID]
    if sent then parts[1] = string.format(GAM.L["AM_IN_YOUR_MAIL"], sent) end
    for _, holder in ipairs(Others.Holders(itemID)) do
        if holder.qty > 0 then
            if #parts < Others.NAMES_SHOWN then
                parts[#parts + 1] = string.format(GAM.L["OC_ON_CHARACTER"], holder.qty, holder.name)
            else
                more = more + holder.qty
            end
        end
    end
    if more > 0 then parts[#parts + 1] = string.format(GAM.L["OC_ON_MORE"], more) end
    return #parts > 0 and table.concat(parts, ", ") or nil
end

-- One tooltip line per character, or an empty list.
function Others.TooltipLines(itemID)
    local lines = {}
    for _, holder in ipairs(itemID and Others.Holders(itemID) or {}) do
        local text = string.format(GAM.L["OC_LINE"], holder.name, holder.qty)
        if holder.listed > 0 then text = text .. string.format(GAM.L["OC_LISTED"], holder.listed) end
        lines[#lines + 1] = text .. " (" .. GAM.UI.MainWindowCommon.FormatAge(holder.at) .. ")"
    end
    return lines
end

local savePending = false
function Others.SaveSoon()
    if savePending then return end
    savePending = true
    C_Timer.After(Others.SAVE_DELAY_SECONDS, function()
        savePending = false
        GAM.Log.Try("Saving this character's stock", Others.SaveOwn)
    end)
end

-- Logging out does not wait for a save that is still due. Bags the game no longer shows
-- have no slots; what was saved before is better than nothing in them.
local function SaveAtLogout()
    if savePending and (C_Container.GetContainerNumSlots(0) or 0) > 0 then
        GAM.Log.Try("Saving this character's stock", Others.SaveOwn)
    end
end

function Others.Init()
    if Others.frame then return end
    local frame = CreateFrame("Frame")
    for _, event in ipairs({ "BAG_UPDATE_DELAYED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYER_LOGOUT" }) do frame:RegisterEvent(event) end
    frame:SetScript("OnEvent", function(_, event)
        if event == "PLAYER_LOGOUT" then SaveAtLogout() else Others.SaveSoon() end
    end)
    Others.frame = frame
    Others.SaveSoon()
end
