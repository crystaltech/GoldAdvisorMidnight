-- GoldAdvisor_Forever/API.lua
-- Public interface for other addons, starting with Leveling Advisor Forever, its leveling
-- companion. Read-only (Open* only shows Gold Advisor's own windows); nothing here buys, posts
-- or sends. Keep these names and return shapes stable; bump API.version when they change.
-- Module: GoldAdvisorForeverAPI (global)

local ADDON_NAME, GAM = ...
local API = { version = 1 }
_G.GoldAdvisorForeverAPI = API
-- Other addons call these, so a Gold Advisor error must not reach them; it goes to
-- Gold Advisor's Debug log instead and the call returns nothing.

-- Price of one item in copper from Gold Advisor's own auction scans on this realm.
-- Returns price, scanTime, reliable, stale (nil when Gold Advisor has never priced it).
-- reliable = false for thin or troll listings Gold Advisor does not believe;
-- stale = older than Gold Advisor's freshness window.
function API.GetPrice(itemID)
    if type(itemID) ~= "number" or not GAM.GetRealmCache then return nil end
    local ok, cache = GAM.Log.Try("API.GetPrice", GAM.GetRealmCache, GAM)
    local entry = ok and type(cache) == "table" and cache[itemID] or nil
    if type(entry) ~= "table" then return nil end
    local price = entry.normal or entry.price
    if type(price) ~= "number" or price <= 0 then return nil end
    local window = (GAM.C and GAM.C.PRICE_STALE_SECONDS) or 600
    local stale = (time() - (entry.ts or 0)) > window
    return price, entry.ts, not entry.unreliable, stale
end

-- Professions Gold Advisor can plan.
function API.Professions()
    if not (GAM.Leveling and GAM.Leveling.Professions) then return {} end
    local ok, list = GAM.Log.Try("API.Professions", GAM.Leveling.Professions)
    return ok and type(list) == "table" and list or {}
end

-- The cheapest plan from this character's current skill to the cap, from live prices.
-- Returns {profession, from, to, reached, cost, expectedCost, incomplete, steps, hasProfession,
-- materials = {{itemID, quantity, cost}}} or nil. incomplete: prices are missing, so both
-- costs are a minimum.
function API.GetLevelingPlan(profession)
    if type(profession) ~= "string" or not (GAM.Leveling and GAM.Leveling.PlanForPlayer) then return nil end
    local ok, plan = GAM.Log.Try("API.GetLevelingPlan", GAM.Leveling.PlanForPlayer, profession)
    if not ok or type(plan) ~= "table" then return nil end
    local materials = {}
    for _, m in ipairs(plan.materials or {}) do
        materials[#materials + 1] = { itemID = m.itemID, quantity = m.quantity, cost = m.cost }
    end
    return { profession = profession, from = plan.from, to = plan.to, reached = plan.reached,
        cost = plan.buyCost, expectedCost = plan.expectedCost, incomplete = plan.incomplete, steps = #(plan.steps or {}),
        hasProfession = plan.hasProfession, materials = materials }
end

-- Show Gold Advisor's main window, or its profession-leveling window for one profession.
function API.Open()
    local mw = GAM.UI and GAM.UI.MainWindow
    if mw and mw.Show then mw.Show(); return true end
    return false
end
function API.OpenLeveling(profession)
    local lw = GAM.UI and GAM.UI.LevelingWindow
    if lw and lw.Toggle then lw.Toggle(profession); return true end
    return false
end
