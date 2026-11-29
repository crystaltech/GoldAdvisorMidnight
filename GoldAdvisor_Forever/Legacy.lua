-- GoldAdvisor_Forever/Legacy.lua
-- Legacy perks that change crafting output.
-- Module: GAM.Legacy
--
-- Legacy points are spent per character on C_Traits trees. Only Master Chef
-- (Professions tree) changes what a craft makes: cooking recipes get a chance
-- to create an extra result. The rank is read live and saved per character,
-- so planning works before trait data loads and on other characters' plans.

local ADDON_NAME, GAM = ...
local Legacy = {}
GAM.Legacy = Legacy

-- Forever client data (wago, build 1.60.1.70707): Professions tree 1187,
-- Master Chef node 110289 (spell 1225457, 5 ranks). Its rank curve
-- (CurvePoint 83391/97510) gives 10% per rank, 50% at rank 5.
local PROFESSIONS_TREE_ID = 1187
local MASTER_CHEF_NODE_ID = 110289
local MASTER_CHEF_CHANCE_PER_RANK = 0.10
-- Working Overtime: node 110290 (spell 1225451), +4% skill-up chance per
-- rank (CurvePoint 83394/97508). Used by the leveling planner.
local WORKING_OVERTIME_NODE_ID = 110290

local liveRank, liveOvertime

local function CharacterKey()
    return (UnitGUID and UnitGUID("player")) or ((UnitName and UnitName("player") or "player")
        .. "-" .. (GetRealmName and GetRealmName() or "realm"))
end

local function Saved()
    if not GAM.db then return nil end
    GAM.db.legacy = GAM.db.legacy or {}
    local key = CharacterKey()
    GAM.db.legacy[key] = GAM.db.legacy[key] or {}
    return GAM.db.legacy[key]
end

local function ReadNodeRank(treeID, nodeID)
    local traits = C_Traits
    if not (traits and traits.GetConfigIDByTreeID and traits.GetNodeInfo) then return nil end
    -- A trait call that errors reads as no rank (Forever trait APIs are not fully verified).
    local ok, configID = pcall(traits.GetConfigIDByTreeID, treeID)
    if not ok or not configID then return nil end
    local okInfo, info = pcall(traits.GetNodeInfo, configID, nodeID)
    if not okInfo or type(info) ~= "table" then return nil end
    return tonumber(info.activeRank) or tonumber(info.ranksPurchased)
end

-- Read the live rank; on a change, save it and reprice.
function Legacy.Refresh()
    local overtime = ReadNodeRank(PROFESSIONS_TREE_ID, WORKING_OVERTIME_NODE_ID)
    if overtime ~= nil then
        liveOvertime = overtime
        local saved = Saved()
        if saved then saved.workingOvertime = overtime end
    end
    local rank = ReadNodeRank(PROFESSIONS_TREE_ID, MASTER_CHEF_NODE_ID)
    if rank == nil then return end
    liveRank = rank
    local saved = Saved()
    if saved and saved.masterChef ~= rank then
        saved.masterChef = rank
        saved.checkedAt = time and time() or nil
        if GAM.State and GAM.State.BumpPriceRevision then GAM.State.BumpPriceRevision() end
        GAM.Log.Info("Legacy: Master Chef rank %d (%d%% extra cooking result chance).",
            rank, math.floor(rank * MASTER_CHEF_CHANCE_PER_RANK * 100 + 0.5))
    end
end

function Legacy.GetMasterChefRank()
    if liveRank then return liveRank end
    local saved = Saved()
    return saved and tonumber(saved.masterChef) or 0
end

function Legacy.GetWorkingOvertimeRank()
    if liveOvertime then return liveOvertime end
    local saved = Saved()
    return saved and tonumber(saved.workingOvertime) or 0
end

-- Expected extra items per craft from Legacy perks. Each proc counts as one
-- item: whether a multi-yield recipe gets one extra or a full extra batch is
-- unconfirmed, and one item errs toward lower output (safe pricing).
function Legacy.ExtraOutputPerCraft(strat)
    if not strat or strat.profession ~= "Cooking" then return 0, nil end
    local rank = Legacy.GetMasterChefRank()
    if rank <= 0 then return 0, nil end
    local chance = rank * MASTER_CHEF_CHANCE_PER_RANK
    return chance, { perk = "Master Chef", rank = rank, chance = chance }
end

local events = CreateFrame("Frame")
for _, event in ipairs({ "PLAYER_LOGIN", "TRAIT_CONFIG_UPDATED", "TRAIT_TREE_CHANGED", "TRAIT_NODE_CHANGED" }) do
    events:RegisterEvent(event)
end
events:SetScript("OnEvent", function()
    if GAM.db then Legacy.Refresh() end
end)
