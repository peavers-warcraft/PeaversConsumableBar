local _, PCBar = ...

--------------------------------------------------------------------------------
-- Priority
--
-- Four keybinds that always use the best thing in your bags for one job:
--
--   Healing     your Healthstone, then your best healing potion
--   Mana        your mana gem, then your best mana potion
--   Drink       mage water first, then the best water you carry
--   Food        mage food first, then the best food you carry
--
-- Each is a named secure button that never appears on screen. A key is bound
-- to it the same way any action bar addon binds one, so it lives in the game's
-- own key bindings: set it from the Key Bindings menu under AddOns, or hover
-- and press in the bind mode in src/UI/KeyBind.lua.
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
-- fight is held and written when it ends.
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
    {
        key = "heal",
        label = "Healing",
        description = "Healthstone, then your best healing potion",
        sequence = { stone = HEALS, potion = HEALS },
    },
    {
        key = "mana",
        label = "Mana",
        description = "Mana gem, then your best mana potion",
        sequence = { stone = MANA, potion = MANA },
    },
    {
        key = "drink",
        label = "Drink",
        description = "Mage water, then your best water",
        want = DRINK,
        conjuredFirst = true,
    },
    {
        key = "food",
        label = "Food",
        description = "Mage food, then your best food",
        want = FOOD,
        conjuredFirst = true,
    },
}

Priority.BY_KEY = {}
for _, slot in ipairs(Priority.SLOTS) do
    slot.button = BUTTON_PREFIX .. slot.label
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

local function Usable(itemID)
    local isUsable = (C_Item and C_Item.IsUsableItem) or _G.IsUsableItem
    if not isUsable then return true end
    -- The first return is false for an item the character cannot use yet: a
    -- level 70 water on a level 20 alt. nil means the client does not know,
    -- which is not a reason to leave an item out.
    local usable = isUsable(itemID)
    return usable ~= false
end

--- Every item in the bags the list knows about and the character can use.
--- @return table candidates { itemID, flags, level }
function Priority:Collect()
    local restores = PCBar.Restores or {}
    local candidates, seen = {}, {}

    for bag = Scanner.FIRST_BAG, Scanner.LastBag() do
        local slots = C_Container.GetContainerNumSlots(bag) or 0
        for slot = 1, slots do
            local info = C_Container.GetContainerItemInfo(bag, slot)
            local itemID = info and info.itemID
            local value = itemID and restores[itemID]

            if value and not seen[itemID] then
                seen[itemID] = true
                if Usable(itemID) then
                    local flags, level = Priority.Unpack(value)
                    candidates[#candidates + 1] = { itemID = itemID, flags = flags, level = level }
                end
            end
        end
    end

    return candidates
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
-- The buttons
--------------------------------------------------------------------------------

Priority.current = {}

local function EnsureButton(slot)
    local button = _G[slot.button]
    if button then return button end

    button = CreateFrame("Button", slot.button, UIParent, "SecureActionButtonTemplate")
    button:Hide()
    -- One edge, as on the bar: both would fire the action twice per key press,
    -- and a castsequence would skip straight past the Healthstone.
    local onKeyDown = GetCVarBool and GetCVarBool("ActionButtonUseKeyDown")
    button:RegisterForClicks(onKeyDown and "AnyDown" or "AnyUp")
    return button
end

--- Whether any of the keybinds has a key. When none has, and the bar is
--- switched off, there is nothing to keep up to date.
function Priority:AnyBound()
    if not GetBindingKey then return false end
    for _, slot in ipairs(self.SLOTS) do
        if GetBindingKey(slot.command) then return true end
    end
    return false
end

--- Choose again for every slot and rewrite the buttons. Held in combat.
function Priority:Update()
    if InCombatLockdown() then
        self.pending = true
        return
    end
    self.pending = nil

    local candidates = self:Collect()

    for _, slot in ipairs(self.SLOTS) do
        local chosen = Priority.Choose(slot, candidates)
        self.current[slot.key] = chosen

        local button = EnsureButton(slot)
        local text = Priority.MacroText(chosen)
        if text then
            button:SetAttribute("type", "macro")
            button:SetAttribute("macrotext", text)
        else
            button:SetAttribute("type", nil)
            button:SetAttribute("macrotext", nil)
        end
    end

    if PCBar.KeyBind and PCBar.KeyBind.Refresh then
        PCBar.KeyBind:Refresh()
    end
end

--- The buttons exist from login, so a key bound to one works before the first
--- bag scan has finished.
function Priority:Initialize()
    if InCombatLockdown() then return end
    for _, slot in ipairs(self.SLOTS) do
        EnsureButton(slot)
    end
end

return Priority
