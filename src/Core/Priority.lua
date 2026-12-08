local _, PCBar = ...

--------------------------------------------------------------------------------
-- Priority
--
-- Four premade buttons that always use the best thing in your bags for one job:
--
--   Healing     your Healthstone, then your best healing potion
--   Mana        your mana gem, then your best mana potion
--   Drink       mage water first, then the best water you carry
--   Food        mage food first, then the best food you carry
--
-- They sit at the front of the bar when switched on, and each is a named secure
-- button, so a key is bound to it the same way an action bar addon binds one:
-- hover it in keybind mode (src/UI/KeyBind.lua) and press the key, or set it in
-- the Key Bindings menu under AddOns. Either way it lives in the game's own key
-- bindings. This file only chooses; Bar and Button draw and wire the buttons.
--
-- WHICH ITEMS DO WHAT IS A GENERATED LIST, NOT A GUESS. The bar files items by
-- class and subclass, which is enough to say "potion" and not enough to say
-- "healing potion": healing, mana and combat potions share a subclass, and
-- water shares one with buff food and fish feasts. The game's spell data does
-- say what each one restores, so scripts/restores.py reads it ahead of time and
-- writes src/Data/Restores.lua. Buff food is left out of it on purpose, so the
-- Food key never eats the feast you were saving.
--
-- HEALTHSTONE THEN POTION IS A CASTSEQUENCE. The button cannot be rewritten in
-- combat, so it cannot swap to the potion once the stone is used. A
-- "/castsequence reset=combat" of the two can: the first press uses the stone,
-- the next the potion, and the sequence starts over when the fight ends. Drink
-- and food are one "/use" each, since nobody eats mid-fight and the button is
-- rewritten the moment the stack runs out.
--
-- COMBAT IS A WALL, AS EVERYWHERE ELSE IN THIS ADDON. A choice made during a
-- fight is held by Core with the rest of the bar and written when it ends.
--------------------------------------------------------------------------------

local Scanner = PCBar.Scanner

local Priority = {}
PCBar.Priority = Priority

-- The flags in src/Data/Restores.lua.
local HEALS, MANA, FOOD, DRINK, CONJURED, POTION = 1, 2, 4, 8, 16, 32
local FLAG_BITS = 64

Priority.FLAGS = {
    HEALS = HEALS, MANA = MANA, FOOD = FOOD, DRINK = DRINK,
    CONJURED = CONJURED, POTION = POTION, BITS = FLAG_BITS,
}

local BUTTON_PREFIX = "PeaversConsumableBar"

--------------------------------------------------------------------------------
-- The slots
--
-- `stone` and `potion` make a two-step sequence; `want` alone makes one use.
-- In both, conjured items come first where `conjuredFirst` says so: a mage's
-- water beats any water you bought, whatever its level.
--------------------------------------------------------------------------------

Priority.SLOTS = {
    -- iconItem: whose icon the button shows, greyed, when there is nothing to
    -- use. Items every client has, read with GetItemIconByID, which needs no
    -- cache and no icon path that could be renamed.
    {
        key = "heal",
        label = "Healing",
        description = "Healthstone, then your best healing potion",
        sequence = { stone = HEALS, potion = HEALS },
        iconItem = 5512, -- Healthstone
    },
    {
        key = "mana",
        label = "Mana",
        description = "Mana gem, then your best mana potion",
        sequence = { stone = MANA, potion = MANA },
        iconItem = 2455, -- Minor Mana Potion
    },
    {
        key = "drink",
        label = "Drink",
        description = "Mage water, then your best water",
        want = DRINK,
        conjuredFirst = true,
        iconItem = 159, -- Refreshing Spring Water
    },
    {
        key = "food",
        label = "Food",
        description = "Mage food, then your best food",
        want = FOOD,
        conjuredFirst = true,
        iconItem = 4540, -- Tough Hunk of Bread
    },
}

Priority.BY_KEY = {}
for _, slot in ipairs(Priority.SLOTS) do
    slot.button = BUTTON_PREFIX .. slot.label
    -- Whether this one is on the bar, once the buttons are switched on.
    slot.configKey = "priority" .. slot.label
    -- What the key binding is attached to, in the game's own binding names.
    slot.command = "CLICK " .. slot.button .. ":LeftButton"
    Priority.BY_KEY[slot.key] = slot
end

-- The names the Key Bindings menu shows. Bindings.xml lists the commands.
_G.BINDING_HEADER_PEAVERSCONSUMABLEBAR = "Peavers Consumable Bar"
for _, slot in ipairs(Priority.SLOTS) do
    _G["BINDING_NAME_" .. slot.command] = slot.label .. ": " .. slot.description
end

--------------------------------------------------------------------------------
-- Choosing
--------------------------------------------------------------------------------

--- Lua 5.1 has no bit operators and WoW's `bit` library is not in the tests'
--- Lua, so the flags are read with arithmetic.
local function Has(flags, bit)
    return flags % (bit * 2) >= bit
end

--- @return number flags, number level
function Priority.Unpack(value)
    local flags = value % FLAG_BITS
    return flags, (value - flags) / FLAG_BITS
end

--- Whether the character is high enough level for the item: a level 70 water
--- is no use to a level 20 alt.
---
--- Read from the item's required level, not from C_Item.IsUsableItem. That can
--- say no straight after a reload to an item the character can use perfectly
--- well, and nothing asks again until the bags next change, so the Drink button
--- came back empty after every /reload until the next drink.
---
--- An item whose data has not arrived yet is let through rather than left out,
--- and reported as pending so the scan is run again once the data lands.
--- @return boolean usable, boolean pending
local function Usable(itemID)
    local getInfo = (C_Item and C_Item.GetItemInfo) or _G.GetItemInfo
    if not getInfo then return true, false end

    local minLevel = select(5, getInfo(itemID))
    if minLevel == nil then
        if C_Item and C_Item.RequestLoadItemDataByID then
            C_Item.RequestLoadItemDataByID(itemID)
        end
        return true, true
    end

    return (UnitLevel("player") or 0) >= minLevel, false
end

--- Every item in the bags the list knows about and the character can use.
--- @return table candidates { itemID, flags, level }
--- @return boolean pending true while some item's data is still on its way
function Priority:Collect()
    local restores = PCBar.Restores or {}
    local candidates, seen = {}, {}
    local pending = false

    for bag = Scanner.FIRST_BAG, Scanner.LastBag() do
        local slots = C_Container.GetContainerNumSlots(bag) or 0
        for slot = 1, slots do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local itemID = info and info.itemID
            local value = itemID and restores[itemID]

            if itemID and value and not seen[itemID] then
                seen[itemID] = true
                local usable, waiting = Usable(itemID)
                pending = pending or waiting
                if usable then
                    local flags, level = Priority.Unpack(value)
                    candidates[#candidates + 1] = { itemID = itemID, flags = flags, level = level }
                end
            end
        end
    end

    return candidates, pending
end

--- Higher level first, then the higher item ID: of two potions at the same
--- level the newer, and a retail Fleeting potion - which expires - sorts after
--- the potion it was made from, so it is drunk first.
local function Better(a, b, conjuredFirst)
    if conjuredFirst then
        local ca, cb = Has(a.flags, CONJURED), Has(b.flags, CONJURED)
        if ca ~= cb then return ca end
    end
    if a.level ~= b.level then return a.level > b.level end
    return a.itemID > b.itemID
end

local function Best(candidates, accept, conjuredFirst)
    local best
    for _, candidate in ipairs(candidates) do
        if accept(candidate.flags) and (not best or Better(candidate, best, conjuredFirst)) then
            best = candidate
        end
    end
    return best and best.itemID
end

--- The item IDs one slot should use, in order. Empty when there is nothing.
--- @param slot table one of Priority.SLOTS
--- @param candidates table from Collect
--- @return table itemIDs
function Priority.Choose(slot, candidates)
    local chosen = {}

    if slot.sequence then
        -- A Healthstone or a mana gem: conjured, and not a potion. Retail's
        -- Fleeting potions are conjured too, which is why "potion" is a flag of
        -- its own.
        local stoneFlag, potionFlag = slot.sequence.stone, slot.sequence.potion
        chosen[#chosen + 1] = Best(candidates, function(flags)
            return Has(flags, stoneFlag) and Has(flags, CONJURED) and not Has(flags, POTION)
        end, false)
        chosen[#chosen + 1] = Best(candidates, function(flags)
            return Has(flags, potionFlag) and Has(flags, POTION)
        end, false)
    else
        chosen[#chosen + 1] = Best(candidates, function(flags)
            return Has(flags, slot.want)
        end, slot.conjuredFirst)
    end

    return chosen
end

--- The macro the slot's button runs, or nil for nothing at all.
--- @param itemIDs table from Choose
--- @return string|nil
function Priority.MacroText(itemIDs)
    if #itemIDs == 0 then return nil end
    if #itemIDs == 1 then return "/use item:" .. itemIDs[1] end

    local entries = {}
    for index, itemID in ipairs(itemIDs) do entries[index] = "item:" .. itemID end
    return "/castsequence reset=combat " .. table.concat(entries, ", ")
end

--------------------------------------------------------------------------------
-- What the bar asks for
--------------------------------------------------------------------------------

-- slot key -> item IDs, from the last Update.
Priority.current = {}

--- The slots on the bar under these settings, in bar order.
--- @param config table
--- @return table slots
function Priority.ActiveSlots(config)
    local active = {}
    if not config.priorityButtons then return active end
    for _, slot in ipairs(Priority.SLOTS) do
        if config[slot.configKey] ~= false then
            active[#active + 1] = slot
        end
    end
    return active
end

--- Choose again for every slot. Only reads the bags, so it is safe in combat;
--- the buttons that act on the choice are rewritten by Bar, out of combat.
--- @return boolean pending true when it should be run again once item data lands
function Priority:Update()
    local candidates, pending = self:Collect()
    for _, slot in ipairs(self.SLOTS) do
        self.current[slot.key] = Priority.Choose(slot, candidates)
    end
    return pending
end

return Priority
