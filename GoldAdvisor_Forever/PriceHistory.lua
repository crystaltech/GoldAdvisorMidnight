-- GoldAdvisor_Forever/PriceHistory.lua
-- One price per item and day for each Auction House, kept for two weeks: the average of
-- the lowest listings that day's scans found. (The lowest of them would sink with every
-- extra scan; days saved before 2026-12-25 still hold it.)
-- Gives an item's usual price: Posting spots bait with it where too little is
-- listed to tell from the listings, Strats details show it, and profit counts on
-- a sale at not much more (Pricing.ExpectedSale). Costs never read it.
-- Module: GAM.PriceHistory

local ADDON_NAME, GAM = ...
local PriceHistory = {}
GAM.PriceHistory = PriceHistory

PriceHistory.KEEP_DAYS = 14   -- today and the 13 days before it
PriceHistory.MIN_DAYS = 2      -- earlier days needed before a price is called usual
PriceHistory.BAIT_MIN_DAYS = 3 -- before it decides alone that a listing is bait

local function Today() return math.floor(time() / 86400) end
PriceHistory.Today = Today

local function Kept(day, today) return day <= today and day > today - PriceHistory.KEEP_DAYS end

-- The active market's saved days per item: { [itemID] = { [day] = copper } }.
local function Book()
    local db = GAM.db
    if not db then return {} end
    db.priceHistory = db.priceHistory or {}
    local key = GAM:GetRealmKey()
    db.priceHistory[key] = db.priceHistory[key] or {}
    return db.priceHistory[key]
end

-- How many scans each of today's averages is from, in the active market: { [itemID] = count }.
local function ScanCounts(today)
    local db = GAM.db
    if not db then return {} end
    if not db.priceHistoryScans or db.priceHistoryScans.day ~= today then db.priceHistoryScans = { day = today, counts = {} } end
    local counts, key = db.priceHistoryScans.counts, GAM:GetRealmKey()
    counts[key] = counts[key] or {}
    return counts[key]
end

-- price: the lowest listing that is neither bait nor a troll's.
function PriceHistory.Record(itemID, price)
    local book, today = Book(), Today()
    local days = book[itemID] or {}
    book[itemID] = days
    for day in pairs(days) do if not Kept(day, today) then days[day] = nil end end
    local counts = ScanCounts(today)
    local before = days[today] and (counts[itemID] or 1) or 0
    counts[itemID] = before + 1
    days[today] = ((days[today] or 0) * before + price) / (before + 1)
end

-- The kept days of an item, oldest first: { ago (0 = today), price }.
function PriceHistory.Days(itemID)
    local list, today = {}, Today()
    for day, price in pairs(Book()[itemID] or {}) do
        if Kept(day, today) then list[#list + 1] = { ago = today - day, price = math.floor(price + 0.5) } end
    end
    table.sort(list, function(a, b) return a.ago > b.ago end)
    return list
end

-- The middle of the earlier days' prices (the lower one of two), so one odd day
-- does not move it. nil with fewer than minDays (MIN_DAYS by default). Second value: earlier days kept.
function PriceHistory.Usual(itemID, minDays)
    local prices = {}
    for _, day in ipairs(PriceHistory.Days(itemID)) do
        if day.ago > 0 then prices[#prices + 1] = day.price end
    end
    if #prices < (minDays or PriceHistory.MIN_DAYS) then return nil, #prices end
    table.sort(prices)
    return prices[math.ceil(#prices / 2)], #prices
end

-- Every market's.
function PriceHistory.Clear()
    if GAM.db and GAM.db.priceHistory then wipe(GAM.db.priceHistory) end
    if GAM.db then GAM.db.priceHistoryScans = nil end
end
