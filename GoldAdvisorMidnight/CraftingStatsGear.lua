-- GoldAdvisorMidnight/CraftingStatsGear.lua
-- Per-profession saved gear sets, per-strategy gear modes, and legacy presets.
-- Module: GAM.CraftingStatsGear

local ADDON_NAME, GAM = ...
local Gear = {}
GAM.CraftingStatsGear = Gear

local Cache = assert(GAM.CraftingStatsCache, "CraftingStatsCache must load before CraftingStatsGear")
local Specialization = GAM.CraftingStatsSpecialization

function Gear.Profession(recipeID, profileKey)
    local api = C_TradeSkillUI
    local lookup = api and api.GetProfessionInfoByRecipeID
    local info
    if recipeID and lookup then
        if GAM.ItemInfoCache then
            info = GAM.ItemInfoCache.ProfessionInfoByRecipe(lookup, recipeID)
        else
            info = lookup(recipeID)
        end
    end
    local def = info and Specialization.ResolveProfessionDefBySkillLine(
        info.parentProfessionID or info.professionID)
    local profileDef = Specialization.ResolveProfessionDef(Specialization.GetProfessionForProfile(profileKey))
    -- Conflicting identities must never attach another profession's equipment
    -- to a recipe profile. Unknown API identities cannot identify live slots.
    if def and profileDef and def.name ~= profileDef.name then return nil end
    if info and not def then return nil end
    def = def or profileDef
    return def and def.name, info
end

-- GUID distinguishes two copies; the item string also detects enchant/quality
-- changes on the same item. Never identify a profession tool by item ID alone.
function Gear.ReadEquipment(recipeID, profileKey)
    local profession, info = Gear.Profession(recipeID, profileKey)
    local api = C_TradeSkillUI
    if not profession or not info or info.profession == nil or not api.GetProfessionSlots
            or not GetInventoryItemLink or not C_Item or not ItemLocation then return nil end
    if (api.IsTradeSkillLinked and api.IsTradeSkillLinked())
            or (api.IsTradeSkillGuild and api.IsTradeSkillGuild()) then return nil end
    local slots = api.GetProfessionSlots(info.profession)
    if type(slots) ~= "table" or #slots == 0 then return nil end
    local equipment, signature = {}, {}
    for _, slot in ipairs(slots) do
        local link = GetInventoryItemLink("player", slot)
        local guid
        if link then
            guid = C_Item.GetItemGUID(ItemLocation:CreateFromEquipmentSlot(slot))
            if not guid then return nil end
        elseif GetInventoryItemID and GetInventoryItemID("player", slot) then
            return nil -- item data is still loading, not an empty slot
        end
        local itemString = link and link:match("item:[^|]+") or nil
        if link and not itemString then return nil end
        equipment[#equipment + 1] = { slot = slot, guid = guid, item = itemString, link = link }
        signature[#signature + 1] = tostring(slot) .. ":" .. (guid or "empty") .. ":" .. (itemString or "")
    end
    table.sort(signature)
    return { profession = profession, slots = equipment, signature = table.concat(signature, ";") }
end

-- An item string also carries the wearer's level and current specialization
-- (item:id:enchant:gem1:gem2:gem3:gem4:suffix:unique:LEVEL:SPEC:...), which
-- change while the same items stay on. Sets and plans store signatures as
-- read, so the comparison leaves those two fields out.
local ITEM_LEVEL_FIELD, ITEM_SPEC_FIELD = 10, 11 -- counting "item" as field 1

local function StableItemString(itemString)
    local fields = {}
    for field in (itemString .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = field end
    if #fields >= ITEM_SPEC_FIELD then fields[ITEM_LEVEL_FIELD], fields[ITEM_SPEC_FIELD] = "", "" end
    return table.concat(fields, ":")
end

-- Signature entries are "slot:GUID:itemString" (an empty slot has no item string).
local function StableSignature(signature)
    local entries = {}
    for entry in signature:gmatch("[^;]+") do
        local slotAndGuid, itemString = entry:match("^([^:]*:[^:]*:)(.*)$")
        if slotAndGuid and itemString ~= "" then entry = slotAndGuid .. StableItemString(itemString) end
        entries[#entries + 1] = entry
    end
    return table.concat(entries, ";")
end

-- True when two equipment signatures name the same items in the same slots,
-- with the same enchants, gems, upgrades and crafting quality.
function Gear.SameEquipment(signature, other)
    if type(signature) ~= "string" or type(other) ~= "string" then return false end
    return signature == other or StableSignature(signature) == StableSignature(other)
end

function Gear.GetSet(character, recipeID, profileKey, mode)
    local profession = Gear.Profession(recipeID, profileKey)
    local sets = character and character.professionGear and character.professionGear[profession]
    local set = sets and sets[mode]
    return set and set.profession == profession and set.mode == mode and set or nil
end

-- Node rating the specialization catalog adds to one recipe's proc stats.
-- nil means the catalog cannot place this recipe; callers must not guess.
local function NodeRatings(character, recipeID, profileKey)
    if not (Specialization and Specialization.ApplyNodeState and Specialization.IsProfile
            and Specialization.IsProfile(profileKey)) then
        return nil
    end
    local probe = Specialization.ApplyNodeState(
        { supportsMulticraft = true, supportsResourcefulness = true }, profileKey, character, recipeID)
    if type(probe) ~= "table" or not probe.nodeHash then return nil end
    local stats = probe.nodeStats or {}
    return {
        multicraft = tonumber(stats.multicraft and stats.multicraft.rating) or 0,
        resourcefulness = tonumber(stats.resourcefulness and stats.resourcefulness.rating) or 0,
    }
end

-- A set is saved once per profession and stays authoritative until the user
-- saves it again. It stores the equipment identity plus the stats Blizzard
-- reported for the open recipe with ordinary reagents only.
function Gear.CaptureSet(snapshot, mode)
    local character, uid, cache = Cache.Ensure()
    local equipment = Gear.ReadEquipment(snapshot.recipeID, snapshot.profileKey)
    if not character or not equipment then return nil, "profession-equipment-unavailable" end
    if snapshot.gearStatContext ~= "base-reagents"
            or (snapshot.multiPercent == nil and snapshot.resPercent == nil) then
        return nil, "recipe-stats-unavailable"
    end
    local nodes = NodeRatings(character, snapshot.recipeID, snapshot.profileKey)
    local sets = character.professionGear[equipment.profession] or {}
    character.professionGear[equipment.profession] = sets
    local old = sets[mode]
    equipment.uid, equipment.mode = uid, mode
    equipment.revision = (old and old.revision or 0) + 1
    equipment.capturedAt = Cache.GetCurrentTimestamp()
    equipment.recipeID, equipment.profileKey = snapshot.recipeID, snapshot.profileKey
    equipment.stats = {
        multicraft = { percent = snapshot.multiPercent, rating = snapshot.multiRating,
            nodeRating = nodes and nodes.multicraft },
        resourcefulness = { percent = snapshot.resPercent, rating = snapshot.resRating,
            nodeRating = nodes and nodes.resourcefulness },
    }
    -- The other mode held the gear this save replaces: it is stranded on the
    -- old items unless the user updates it too.
    local otherMode = mode == "multicraft" and "resourcefulness" or "multicraft"
    local other = sets[otherMode]
    local linked = old and other and not Gear.SameEquipment(old.signature, equipment.signature)
        and Gear.SameEquipment(other.signature, old.signature) and otherMode or nil
    sets[mode] = equipment
    Cache.TouchRevision(character, cache, equipment.profession)
    return equipment, nil, linked
end

-- Profession ratings convert to a chance linearly, so only the node part of
-- the captured rating is exchanged for the target recipe's node rating.
-- Without both node ratings and a rating, the captured chance is used as-is.
local function DeriveStat(entry, targetNodeRating)
    local percent = type(entry) == "table" and tonumber(entry.percent) or nil
    if percent == nil then return nil, false end
    local rating, captured = tonumber(entry.rating), tonumber(entry.nodeRating)
    if rating and rating > 0 and captured and targetNodeRating then
        return math.max(0, percent * (rating - captured + targetNodeRating) / rating), true
    end
    return percent, false
end

-- Exact stats Blizzard reported for one recipe while this set was worn.
local function ExactRecipeStats(set, recipeID)
    local recipes = type(set) == "table" and type(set.recipes) == "table" and set.recipes or nil
    local entry = recipes and recipeID and recipes[tostring(recipeID)]
    return type(entry) == "table" and entry or nil
end

-- True when the set can price this recipe: exact stats for it, or stats
-- saved with the set to estimate from. Sets saved before stats were stored
-- have neither until they are worn with the profession open.
function Gear.HasStatsFor(set, recipeID)
    return type(set) == "table" and (type(set.stats) == "table" or ExactRecipeStats(set, recipeID) ~= nil)
end

-- Called whenever a recipe's ordinary stats are read (the profession sweep,
-- Refresh Recipe, an opened recipe). When the worn profession items are
-- exactly a saved set, that set keeps this recipe's numbers, so sets fill
-- themselves as they are worn, including sets saved before stats were stored.
function Gear.StoreRecipeStats(snapshot)
    if type(snapshot) ~= "table" or snapshot.temporaryBuff or not snapshot.recipeID
            or snapshot.gearStatContext ~= "base-reagents"
            or (snapshot.multiPercent == nil and snapshot.resPercent == nil) then
        return false
    end
    local character, _, cache = Cache.Ensure()
    if type(character) ~= "table" or type(character.professionGear) ~= "table"
            or next(character.professionGear) == nil then
        return false
    end
    -- The profession sweep reads the worn items once per batch.
    local equipment = snapshot.wornEquipment or Gear.ReadEquipment(snapshot.recipeID, snapshot.profileKey)
    local sets = equipment and character.professionGear and character.professionGear[equipment.profession]
    if type(sets) ~= "table" then return false end
    local key, changed = tostring(snapshot.recipeID), false
    for _, mode in ipairs({ "multicraft", "resourcefulness" }) do
        local set = sets[mode]
        if type(set) == "table" and set.profession == equipment.profession
                and Gear.SameEquipment(set.signature, equipment.signature) then
            set.recipes = type(set.recipes) == "table" and set.recipes or {}
            local old = set.recipes[key]
            local entry = {
                multiPercent = snapshot.multiPercent, resPercent = snapshot.resPercent,
                supportsMulticraft = snapshot.supportsMulticraft,
                supportsResourcefulness = snapshot.supportsResourcefulness,
                nodeHash = snapshot.nodeHash,
            }
            if type(old) ~= "table" or old.multiPercent ~= entry.multiPercent
                    or old.resPercent ~= entry.resPercent
                    or old.supportsMulticraft ~= entry.supportsMulticraft
                    or old.supportsResourcefulness ~= entry.supportsResourcefulness then
                entry.capturedAt = Cache.GetCurrentTimestamp()
                set.recipes[key] = entry
                changed = true
            end
        end
    end
    if changed then Cache.TouchRevision(character, cache, equipment.profession) end
    return changed
end

-- A set's stats for one recipe: the exact numbers read while it was worn, or
-- else an estimate from the stats saved with the set, moved to this recipe
-- by its specialization nodes.
function Gear.RecipeStats(character, set, recipeID, profileKey)
    local exact = ExactRecipeStats(set, recipeID)
    if exact then
        return {
            recipeID = recipeID, profileKey = profileKey, profession = set.profession,
            multiPercent = exact.multiPercent, resPercent = exact.resPercent,
            supportsMulticraft = exact.supportsMulticraft,
            supportsResourcefulness = exact.supportsResourcefulness,
            capturedAt = exact.capturedAt or set.capturedAt,
            gearPreset = set.mode, source = "gear-set-" .. tostring(set.mode),
            gearStatScaling = "recipe-exact",
        }
    end
    local nodes = NodeRatings(character, recipeID, profileKey)
    local stats = set.stats or {}
    local multi, multiScaled = DeriveStat(stats.multicraft, nodes and nodes.multicraft)
    local res, resScaled = DeriveStat(stats.resourcefulness, nodes and nodes.resourcefulness)
    local snapshot = {
        recipeID = recipeID, profileKey = profileKey, profession = set.profession,
        multiPercent = multi, resPercent = res, capturedAt = set.capturedAt,
        gearPreset = set.mode, source = "gear-set-" .. tostring(set.mode),
        gearStatScaling = (multiScaled or resScaled) and "node-scaled" or "profession-wide",
    }
    -- Recipe capability comes from this recipe's own capture, never the set's.
    local recipe = type(character.recipes) == "table" and character.recipes[tostring(recipeID)] or nil
    if type(recipe) == "table" then
        snapshot.supportsMulticraft = recipe.supportsMulticraft
        snapshot.supportsResourcefulness = recipe.supportsResourcefulness
        -- Captures saved before 2.3.3 may lack the flags; the stats they did
        -- observe still show which procs the recipe has.
        if recipe.multiPercent ~= nil or recipe.resPercent ~= nil then
            if snapshot.supportsMulticraft == nil then snapshot.supportsMulticraft = recipe.multiPercent ~= nil end
            if snapshot.supportsResourcefulness == nil then snapshot.supportsResourcefulness = recipe.resPercent ~= nil end
        end
    end
    -- A set saved on a recipe without one proc never observed that chance for
    -- this gear. Price it at zero rather than the workbook default.
    if multi == nil and res ~= nil then snapshot.multiPercent = 0 end
    if res == nil and multi ~= nil then snapshot.resPercent = 0 end
    return snapshot
end

function Gear.Requirement(character, recipeID, profileKey, mode)
    local set = Gear.GetSet(character, recipeID, profileKey, mode)
    if not set then return nil end
    return { uid = set.uid, profession = set.profession, mode = mode,
        signature = set.signature, slots = Cache.CopySerializableTable(set.slots) }
end

-- Read-only summary of one saved set for the gear menu. `current` is the
-- crafter's equipment from ReadEquipment; nil means it could not be read, so
-- `equipped` stays nil instead of claiming a mismatch.
function Gear.Describe(character, recipeID, profileKey, mode, current)
    local set = Gear.GetSet(character, recipeID, profileKey, mode)
    if not set then return nil end
    local items = {}
    for _, slot in ipairs(set.slots or {}) do
        if slot.link then items[#items + 1] = slot.link end
    end
    local equipped
    if current and current.profession == set.profession then
        equipped = Gear.SameEquipment(current.signature, set.signature)
    end
    return {
        capturedAt = set.capturedAt,
        revision = set.revision,
        items = items,
        equipped = equipped,
        -- No stats for this recipe yet: wearing the set with the profession
        -- open fills them in.
        needsResave = not Gear.HasStatsFor(set, recipeID),
    }
end

function Gear.IsEquipped(requirement, recipeID, profileKey)
    local _, uid = Cache.Ensure()
    if not requirement or uid ~= requirement.uid then return false end
    local equipment = Gear.ReadEquipment(recipeID, profileKey)
    return equipment and equipment.profession == requirement.profession
        and Gear.SameEquipment(equipment.signature, requirement.signature) or false
end

-- True when this character saved the requirement's set again, with other
-- items, after a plan copied it. The plan was priced with the old set, and
-- Equip cannot bring the old items back, so the plan needs the current setup.
function Gear.IsSavedAgain(requirement, recipeID, profileKey)
    local character, uid = Cache.Ensure()
    if not requirement or not requirement.mode or uid ~= requirement.uid then return false end
    local set = Gear.GetSet(character, recipeID, profileKey, requirement.mode)
    return set ~= nil and not Gear.SameEquipment(set.signature, requirement.signature)
end

local function T(key, fallback, ...)
    local value = (GAM.L and GAM.L[key]) or fallback
    if select("#", ...) > 0 then return string.format(value, ...) end
    return value
end

-- Finds a saved item by GUID in the bags or in another profession slot.
local function LocateItem(guid, equipped)
    for slot in pairs(equipped) do
        local location = ItemLocation:CreateFromEquipmentSlot(slot)
        if C_Item.DoesItemExist(location) and C_Item.GetItemGUID(location) == guid then
            return location, function() PickupInventoryItem(slot) end
        end
    end
    for bag = 0, (NUM_TOTAL_EQUIPPED_BAG_SLOTS or 5) do
        for bagSlot = 1, C_Container.GetContainerNumSlots(bag) do
            local location = ItemLocation:CreateFromBagAndSlot(bag, bagSlot)
            if C_Item.DoesItemExist(location) and C_Item.GetItemGUID(location) == guid then
                return location, function() C_Container.PickupContainerItem(bag, bagSlot) end
            end
        end
    end
end

local function PutCursorInFreeBag()
    for bag = 0, (NUM_BAG_SLOTS or 4) do
        local free, family = C_Container.GetContainerNumFreeSlots(bag)
        if free and free > 0 and family == 0 then
            if bag == 0 then PutItemInBackpack() else PutItemInBag(C_Container.ContainerIDToInventoryID(bag)) end
            return true
        end
    end
    return false
end

-- Swaps the saved profession items onto the character. Items move one click
-- at a time on the server, so a slot whose item is still locked from an
-- earlier swap is left for the next click. Returns done, message.
function Gear.Equip(requirement, recipeID, profileKey)
    local _, uid = Cache.Ensure()
    if not requirement or uid ~= requirement.uid then
        return false, T("GEAR_EQUIP_WRONG_CHARACTER", "This set belongs to another character.")
    end
    if InCombatLockdown and InCombatLockdown() then
        return false, T("WF_LEAVE_COMBAT", "Leave combat before crafting.")
    end
    if (UnitCastingInfo and UnitCastingInfo("player")) or (CursorHasItem and CursorHasItem()) then
        return false, T("GEAR_EQUIP_BUSY", "Finish your current cast and empty the cursor, then try again.")
    end
    local current = Gear.ReadEquipment(recipeID, profileKey)
    if not current or current.profession ~= requirement.profession then
        return false, T("ERR_GEAR_EQUIPMENT", "Your profession equipment could not be read yet. Wait for the profession window to finish loading, then try again.")
    end
    local equipped = {}
    for _, entry in ipairs(current.slots) do equipped[entry.slot] = entry end
    local missing, waiting, noSpace, moved = {}, false, false, false
    for _, want in ipairs(requirement.slots or {}) do
        -- Read the slot live: an earlier swap in this loop may have filled it.
        local slotLocation = ItemLocation:CreateFromEquipmentSlot(want.slot)
        local haveGUID = C_Item.DoesItemExist(slotLocation) and C_Item.GetItemGUID(slotLocation) or nil
        if equipped[want.slot] and haveGUID ~= want.guid then
            if C_Item.IsLocked(slotLocation) then
                waiting = true
            elseif not want.guid then
                PickupInventoryItem(want.slot)
                if PutCursorInFreeBag() then moved = true else noSpace = true; ClearCursor() end
            else
                local location, pickup = LocateItem(want.guid, equipped)
                if not location then
                    missing[#missing + 1] = want.link or want.item or tostring(want.slot)
                elseif C_Item.IsLocked(location) then
                    waiting = true
                else
                    pickup()
                    EquipCursorItem(want.slot)
                    if CursorHasItem() then ClearCursor() else moved = true end
                end
            end
        end
    end
    if #missing > 0 then
        return false, T("GEAR_EQUIP_MISSING", "Not in your bags: %s. Take it from the bank, then click again.",
            table.concat(missing, ", "))
    end
    if noSpace then return false, T("GEAR_EQUIP_NO_SPACE", "Free a bag slot to unequip the extra profession item.") end
    if waiting then return true, T("GEAR_EQUIP_AGAIN", "Some items are still moving. Click again to finish equipping the set.") end
    if not moved then
        -- Every saved item is already in place, so the items themselves
        -- changed (upgrade or enchant) since the set was saved.
        return false, T("GEAR_EQUIP_CHANGED", "The saved items are equipped but were upgraded or re-enchanted since the set was saved. Save the set again.")
    end
    return true, T("GEAR_EQUIP_STARTED", "Equipping the saved profession set.")
end
local GEAR_MODES = {
    auto = true,
    multicraft = true,
    resourcefulness = true,
}

function Gear.NormalizeMode(mode)
    mode = tostring(mode or "auto"):lower()
    return GEAR_MODES[mode] and mode or "auto"
end

function Gear.GetPreset(character, recipeID, profileKey, mode)
    mode = Gear.NormalizeMode(mode)
    if not Gear.Profession(recipeID, profileKey) then return nil end
    local set = Gear.GetSet(character, recipeID, profileKey, mode)
    if set then
        -- Sets saved before stats were stored price only the recipes read
        -- while they were worn.
        if not Gear.HasStatsFor(set, recipeID) then return nil end
        return Gear.RecipeStats(character, set, recipeID, profileKey)
    end
    if mode == "auto" or not recipeID or type(character) ~= "table"
            or type(character.gearPresets) ~= "table" then
        return nil
    end
    local recipePresets = character.gearPresets[tostring(recipeID)]
    local snapshot = type(recipePresets) == "table" and recipePresets[mode] or nil
    if type(snapshot) == "table"
            and (not snapshot.profileKey or not profileKey or snapshot.profileKey == profileKey) then
        return snapshot
    end
    return nil
end

function Gear.FindPresetCrafter(cache, currentUID, recipeID, profileKey, mode)
    if not recipeID or type(cache) ~= "table" or type(cache.characters) ~= "table" then
        return nil
    end
    local bestCharacter, bestUID, bestSnapshot, bestCapturedAt
    for uid, character in pairs(cache.characters) do
        if uid ~= currentUID and type(character) == "table" then
            local snapshot = Gear.GetPreset(character, recipeID, profileKey, mode)
            local capturedAt = snapshot and (tonumber(snapshot.capturedAt) or 0) or nil
            if snapshot and (not bestSnapshot
                    or capturedAt > bestCapturedAt
                    or (capturedAt == bestCapturedAt and tostring(uid) < tostring(bestUID))) then
                bestCharacter, bestUID, bestSnapshot, bestCapturedAt =
                    character, uid, snapshot, capturedAt
            end
        end
    end
    return bestCharacter, bestUID, bestSnapshot, bestCapturedAt
end

function Gear.GetModeForStrategy(strat, patchTag)
    local stratID = type(strat) == "table" and strat.id or nil
    local defaultPatch = GAM.C and GAM.C.DEFAULT_PATCH
    local patch = stratID and GAM.GetPatchDB and GAM:GetPatchDB(patchTag or defaultPatch) or nil
    return Gear.NormalizeMode(patch and patch.gearModes and patch.gearModes[stratID])
end

function Gear.SetModeForStrategy(strat, mode, patchTag)
    local stratID = type(strat) == "table" and strat.id or nil
    if not stratID then return false, "missing-strategy" end
    local defaultPatch = GAM.C and GAM.C.DEFAULT_PATCH
    local patch = GAM.GetPatchDB and GAM:GetPatchDB(patchTag or defaultPatch) or nil
    if not patch then return false, "no-db" end
    patch.gearModes = patch.gearModes or {}
    mode = Gear.NormalizeMode(mode)
    if patch.gearModes[stratID] ~= mode then
        patch.gearModes[stratID] = mode
        local character, _, cache = Cache.Ensure()
        Cache.TouchRevision(character, cache, strat.profession)
    end
    return true, mode
end
