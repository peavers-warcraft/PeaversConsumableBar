local _, PCBar = ...

--------------------------------------------------------------------------------
-- KeyBind
--
-- Bind mode for the four priority keybinds, the way action bar addons do it:
-- hover a slot and press the key. Escape over a slot clears its keys; Escape
-- anywhere else, or Done, leaves bind mode.
--
-- The keys go into the game's own key bindings with SetBindingClick and are
-- saved to whichever set is in use, per character or account-wide, exactly as
-- an action bar's are. So the Key Bindings menu shows them under AddOns, and
-- binding them there instead works just as well.
--
-- A slot can hold more than one key, as an action button can. Pressing a key
-- already bound to something else takes it over, which is what the game's own
-- menu does too.
--
-- Binding is refused in combat - the game does not allow it - and bind mode
-- closes itself if a fight starts.
--------------------------------------------------------------------------------

local PeaversCommons = _G.PeaversCommons
local Utils = PeaversCommons.Utils
local W = PeaversCommons.Widgets
local Style = PeaversCommons.Style

local Priority = PCBar.Priority

local KeyBind = {}
PCBar.KeyBind = KeyBind

local TILE_WIDTH = 300
local TILE_HEIGHT = 44
local ICON_SIZE = 36
local PAD = 16
local EMPTY_ICON = 134400 -- INV_Misc_QuestionMark

-- Pressed alone, these are a modifier being held on the way to the real key.
local MODIFIERS = {
    LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true,
    LALT = true, RALT = true, LMETA = true, RMETA = true, UNKNOWN = true,
}

local MOUSE_BUTTONS = {
    MiddleButton = "BUTTON3", Button4 = "BUTTON4", Button5 = "BUTTON5",
}

--------------------------------------------------------------------------------
-- Keys
--------------------------------------------------------------------------------

--- The binding string for a key press, modifiers included, in the game's own
--- order. nil for a modifier on its own.
--- @param key string
--- @return string|nil
function KeyBind.Chord(key)
    if not key or MODIFIERS[key] then return nil end
    key = MOUSE_BUTTONS[key] or key

    if CreateKeyChordStringUsingMetaKeyState then
        return CreateKeyChordStringUsingMetaKeyState(key)
    end

    return (IsAltKeyDown() and "ALT-" or "")
        .. (IsControlKeyDown() and "CTRL-" or "")
        .. (IsShiftKeyDown() and "SHIFT-" or "")
        .. key
end

--- Every key bound to a slot, readable.
--- @return string
function KeyBind.KeysText(slot)
    local keys = { GetBindingKey(slot.command) }
    if #keys == 0 then return "Not bound" end

    for index, key in ipairs(keys) do
        keys[index] = GetBindingText and GetBindingText(key, "KEY_") or key
    end
    return table.concat(keys, ", ")
end

local function Save()
    if SaveBindings and GetCurrentBindingSet then
        SaveBindings(GetCurrentBindingSet())
    end
end

--- @return boolean whether it happened
function KeyBind:Bind(slot, chord)
    if InCombatLockdown() then
        Utils.Print(PCBar, "Keys cannot be bound in combat.")
        return false
    end

    -- false is a refusal; older clients return nothing at all on success.
    if SetBindingClick(chord, slot.button, "LeftButton") == false then
        return false
    end
    Save()
    Utils.Print(PCBar, ("%s bound to %s."):format(
        GetBindingText and GetBindingText(chord, "KEY_") or chord, slot.label))
    return true
end

--- @return boolean whether it happened
function KeyBind:Clear(slot)
    if InCombatLockdown() then
        Utils.Print(PCBar, "Keys cannot be unbound in combat.")
        return false
    end

    local keys = { GetBindingKey(slot.command) }
    for _, key in ipairs(keys) do
        SetBinding(key)
    end
    if #keys > 0 then
        Save()
        Utils.Print(PCBar, slot.label .. " unbound.")
    end
    return true
end

--------------------------------------------------------------------------------
-- What each slot would use right now
--------------------------------------------------------------------------------

--- @return string description, number icon
function KeyBind.Current(slot)
    local chosen = Priority.current[slot.key] or {}
    if #chosen == 0 then return "Nothing in your bags", EMPTY_ICON end

    local names = {}
    for index, itemID in ipairs(chosen) do
        names[index] = C_Item.GetItemNameByID(itemID) or ("Item " .. itemID)
    end
    return table.concat(names, ", then "), C_Item.GetItemIconByID(chosen[1]) or EMPTY_ICON
end

--------------------------------------------------------------------------------
-- The bind mode frame
--------------------------------------------------------------------------------

local function Tile(parent, slot, index)
    local tile = CreateFrame("Button", nil, parent, "BackdropTemplate")
    tile:SetSize(TILE_WIDTH, TILE_HEIGHT)
    tile:SetPoint("TOPLEFT", PAD, -(44 + (index - 1) * (TILE_HEIGHT + 6)))
    tile:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8x8", edgeFile = "Interface\\Buttons\\WHITE8x8", edgeSize = 1 })
    tile:SetBackdropColor(0, 0, 0, 0.35)
    tile:SetBackdropBorderColor(1, 1, 1, 0.08)
    tile:RegisterForClicks("AnyUp")

    local icon = tile:CreateTexture(nil, "ARTWORK")
    icon:SetSize(ICON_SIZE, ICON_SIZE)
    icon:SetPoint("LEFT", 4, 0)
    icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)
    tile.icon = icon

    local label = Style.Label(tile, slot.label, Style.Size.label, Style.Alpha.primary)
    label:SetPoint("TOPLEFT", icon, "TOPRIGHT", 8, -2)

    local keys = Style.Label(tile, "", Style.Size.label, Style.Alpha.primary,
        { color = Style.Accent })
    keys:SetPoint("TOPRIGHT", -8, -6)
    tile.keys = keys

    local using = Style.Label(tile, "", Style.Size.value, Style.Alpha.secondary)
    using:SetPoint("BOTTOMLEFT", icon, "BOTTOMRIGHT", 8, 2)
    using:SetPoint("RIGHT", -8, 0)
    tile.using = using

    -- Keyboard only while hovered, so typing goes nowhere else for just as long
    -- as the cursor says it should.
    tile:SetScript("OnEnter", function(self)
        self:SetBackdropBorderColor(1, 1, 1, 0.35)
        self:EnableKeyboard(true)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText(slot.label)
        GameTooltip:AddLine(slot.description, 1, 1, 1, true)
        GameTooltip:AddLine("Press a key to bind it. Escape clears.", 0.6, 0.6, 0.6, true)
        GameTooltip:Show()
    end)

    tile:SetScript("OnLeave", function(self)
        self:SetBackdropBorderColor(1, 1, 1, 0.08)
        self:EnableKeyboard(false)
        GameTooltip:Hide()
    end)

    tile:SetScript("OnKeyDown", function(_, key)
        if key == "ESCAPE" then
            KeyBind:Clear(slot)
        else
            local chord = KeyBind.Chord(key)
            if chord then KeyBind:Bind(slot, chord) end
        end
        KeyBind:Refresh()
    end)

    -- Mouse buttons and the wheel bind too. Left and right click are left alone:
    -- binding those would take over the mouse.
    tile:SetScript("OnMouseDown", function(_, button)
        if MOUSE_BUTTONS[button] then
            KeyBind:Bind(slot, KeyBind.Chord(button))
            KeyBind:Refresh()
        end
    end)

    tile:EnableMouseWheel(true)
    tile:SetScript("OnMouseWheel", function(_, delta)
        KeyBind:Bind(slot, KeyBind.Chord(delta > 0 and "MOUSEWHEELUP" or "MOUSEWHEELDOWN"))
        KeyBind:Refresh()
    end)

    tile.slot = slot
    return tile
end

function KeyBind:Build()
    if self.frame then return self.frame end

    local height = 44 + #Priority.SLOTS * (TILE_HEIGHT + 6) + 50
    local frame = W:CreatePanel(UIParent, {
        name = "PeaversConsumableBarKeyBind",
        width = TILE_WIDTH + PAD * 2,
        height = height,
    })
    frame:SetPoint("CENTER", 0, 120)
    frame:SetFrameStrata("DIALOG")
    frame:SetMovable(true)
    frame:EnableMouse(true)
    frame:RegisterForDrag("LeftButton")
    frame:SetScript("OnDragStart", frame.StartMoving)
    frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
    frame:SetClampedToScreen(true)
    frame:Hide()

    -- Escape closes it like any other window - when no slot is hovered, since a
    -- hovered slot takes Escape for itself.
    tinsert(UISpecialFrames, "PeaversConsumableBarKeyBind")

    local title = Style.Label(frame, "Consumable Keybinds", Style.Size.hero, Style.Alpha.primary)
    title:SetPoint("TOPLEFT", PAD, -14)

    frame.tiles = {}
    for index, slot in ipairs(Priority.SLOTS) do
        frame.tiles[index] = Tile(frame, slot, index)
    end

    local done = W:CreateButton(frame, "Done", {
        width = 100,
        onClick = function() frame:Hide() end,
    })
    done:SetPoint("BOTTOMRIGHT", -PAD, 12)

    local hint = Style.Label(frame, "Hover a slot and press a key.", Style.Size.value, Style.Alpha.muted)
    hint:SetPoint("BOTTOMLEFT", PAD, 18)

    frame:SetScript("OnShow", function() KeyBind:Refresh() end)
    frame:RegisterEvent("PLAYER_REGEN_DISABLED")
    frame:SetScript("OnEvent", function(self) self:Hide() end)

    self.frame = frame
    return frame
end

--- Bring the tiles up to date: what each slot would use, and its keys.
function KeyBind:Refresh()
    local frame = self.frame
    if not frame or not frame:IsShown() then return end

    for _, tile in ipairs(frame.tiles) do
        local using, icon = KeyBind.Current(tile.slot)
        tile.icon:SetTexture(icon)
        tile.using:SetText(using)
        tile.keys:SetText(KeyBind.KeysText(tile.slot))
    end
end

function KeyBind:Open()
    if InCombatLockdown() then
        Utils.Print(PCBar, "Keys cannot be bound in combat.")
        return
    end
    -- Fresh choices, so the tiles name what a key would use right now.
    Priority:Update()
    self:Build():Show()
end

function KeyBind:Toggle()
    if self.frame and self.frame:IsShown() then
        self.frame:Hide()
    else
        self:Open()
    end
end

return KeyBind
