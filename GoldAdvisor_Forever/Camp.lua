-- GoldAdvisor_Forever/Camp.lua
-- What players place at a campfire: buffs and crafting stations, who can place
-- them and what one costs. It only reads.
-- Module: GAM.Camp

local ADDON_NAME, GAM = ...
local function L(key, ...)
    local value = GAM.L[key]
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

local Camp = {}
GAM.Camp = Camp

local function Money(copper) return GAM.Pricing.FormatPrice(math.floor(copper)) end

-- { itemID, data (from CampData), usable (this character can place it), held,
-- unit and source ("buy" or "craft": the cheapest way to get one) }
function Camp.Get(itemID, skills)
    local data = GAM.CampData.items[itemID]
    local unit, source = GAM.ItemCost.Cheapest(itemID, 1)
    return { itemID = itemID, data = data, held = GAM.Stock.Owned(itemID).held, unit = unit, source = source,
        usable = ((skills or GAM.Leveling.SkillLevels())[data.skillLine] or 0) >= data.skill }
end

-- What this character can place first, then by profession and skill. The other
-- faction's banner is left out.
function Camp.List()
    local list, skills, faction = {}, GAM.Leveling.SkillLevels(), UnitFactionGroup("player")
    for itemID, data in pairs(GAM.CampData.items) do
        if not data.faction or data.faction == faction then list[#list + 1] = Camp.Get(itemID, skills) end
    end
    table.sort(list, function(a, b)
        if a.usable ~= b.usable then return a.usable end
        if a.data.profession ~= b.data.profession then return a.data.profession < b.data.profession end
        if a.data.skill ~= b.data.skill then return a.data.skill < b.data.skill end
        return a.itemID < b.itemID
    end)
    return list
end

function Camp.Cost(item)
    if not item.unit then return nil end
    return item.source == "craft" and L("CR_CRAFT", Money(item.unit)) or Money(item.unit)
end

-- What the materials for one cost to buy, and "2 x Simple Wood, 1 x Iron Bar".
-- The cost is nil when one of them has no price.
function Camp.Materials(item)
    local total, names = 0, {}
    for index, mat in ipairs(item.data.mats) do
        local unit = GAM.ItemCost.Buy(mat[1], mat[2])
        total = total and unit and total + unit * mat[2]
        names[index] = L("CR_BUNDLE", mat[2], (GAM.ItemCost.Name(mat[1])))
    end
    return total, table.concat(names, ", ")
end

-- "Place a Tanning Rack at a campfire (Leatherworking 125), or use someone
-- else's. One costs about 65s." for a station a recipe asks for; nil when it is
-- not a camp station.
function Camp.StationHelp(station)
    local itemID = station and GAM.CampData.stations[station]
    if not itemID then return nil end
    local item = Camp.Get(itemID)
    local text = L("CM_STATION", (GAM.ItemCost.Name(itemID)), item.data.profession, item.data.skill)
    return item.unit and text .. " " .. L("CM_STATION_COST", Money(item.unit)) or text
end

-- Prices every camp item and its materials. Returns false away from the
-- Auction House.
function Camp.Scan()
    local itemIDs = {}
    for itemID, data in pairs(GAM.CampData.items) do
        itemIDs[#itemIDs + 1] = itemID
        for _, mat in ipairs(data.mats) do itemIDs[#itemIDs + 1] = mat[1] end
    end
    return GAM.ItemCost.Scan(itemIDs, "camp")
end
