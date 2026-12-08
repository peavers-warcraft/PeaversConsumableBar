local _, PCBar = ...

--------------------------------------------------------------------------------
-- KeyBind
--
-- Keybind mode, the way action bar addons do it: the Healing, Mana, Drink and
-- Food buttons on the bar light up, you hover one and press the key you want.
-- Escape over a button clears its keys; Done, or Escape anywhere else, leaves
-- keybind mode.
--
-- The keys go into the game's own key bindings with SetBindingClick and are
-- saved to whichever set is in use, per character or account-wide, exactly as
-- an action bar's are. So the Key Bindings menu lists them under AddOns, and
-- binding them there works just as well.
--
-- A button can hold more than one key, as an action button can. Pressing a key
-- already bound to something else takes it over, which is what the game's own
-- menu does too.
--
-- Binding is refused in combat - the game does not allow it - and keybind mode
-- ends itself if a fight starts.
--------------------------------------------------------------------------------

local PeaversCommons = _G.PeaversCommons
local Utils = PeaversCommons.Utils
local W = PeaversCommons.Widgets
local Style = PeaversCommons.Style

local Bar = PCBar.Bar

local KeyBind = {}
PCBar.KeyBind = KeyBind

-- Pressed alone, these are a modifier being held on the way to the real key.
local MODIFIERS = {
    LSHIFT = true, RSHIFT = true, LCTRL = true, RCTRL = true,
    LALT = true, RALT = true, LMETA = true, RMETA = true, UNKNOWN = true,
}

-- Left and right click are left out: binding those would take over the mouse.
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
    if not chord then return false end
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
-- The overlay on each slot button
--
-- A plain frame over the secure button, never part of it: it takes the mouse
-- and, while hovered, the keyboard, so a press during keybind mode binds rather
-- than drinks. Built the first time keybind mode is entered.
--------------------------------------------------------------------------------

local function ShowOverlayTooltip(overlay, slot)
    GameTooltip:SetOwner(overlay, "ANCHOR_RIGHT")
    GameTooltip:SetText(slot.label)
    GameTooltip:AddLine(slot.description, 1, 1, 1, true)
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Keys: " .. KeyBind.KeysText(slot), 1, 0.82, 0)
    GameTooltip:AddLine("Press a key to bind it. Escape clears.", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
end

local function Overlay(button)
    if button.bindOverlay then return button.bindOverlay end

    local overlay = CreateFrame("Frame", nil, button.frame)
    overlay:SetAllPoints()
    overlay:SetFrameLevel(button.frame:GetFrameLevel() + 10)
    overlay:EnableMouse(true)
    overlay:EnableMouseWheel(true)
    overlay:Hide()

    local tint = overlay:CreateTexture(nil, "OVERLAY")
    tint:SetAllPoints()
    local accent = Style.Accent or { 0.23, 0.74, 0.97 }
    tint:SetColorTexture(accent[1] or 0.23, accent[2] or 0.74, accent[3] or 0.97, 0.5)
    -- Half of that at rest, all of it under the cursor.
    tint:SetAlpha(0.5)
    overlay.tint = tint

    local function Finish()
        Bar:RefreshHotkeys()
        if GameTooltip:IsOwned(overlay) then ShowOverlayTooltip(overlay, button.slot) end
    end

    -- Keyboard only while hovered, so typing goes nowhere else for just as long
    -- as the cursor says it should.
    overlay:SetScript("OnEnter", function(self)
        self:EnableKeyboard(true)
        self.tint:SetAlpha(1)
        if button.slot then ShowOverlayTooltip(self, button.slot) end
    end)

    overlay:SetScript("OnLeave", function(self)
        self:EnableKeyboard(false)
        self.tint:SetAlpha(0.5)
        GameTooltip:Hide()
    end)

    overlay:SetScript("OnKeyDown", function(_, key)
        if not button.slot then return end
        if key == "ESCAPE" then
            KeyBind:Clear(button.slot)
        else
            KeyBind:Bind(button.slot, KeyBind.Chord(key))
        end
        Finish()
    end)

    overlay:SetScript("OnMouseDown", function(_, mouseButton)
        if button.slot and MOUSE_BUTTONS[mouseButton] then
            KeyBind:Bind(button.slot, KeyBind.Chord(mouseButton))
            Finish()
        end
    end)

    overlay:SetScript("OnMouseWheel", function(_, delta)
        if not button.slot then return end
        KeyBind:Bind(button.slot, KeyBind.Chord(delta > 0 and "MOUSEWHEELUP" or "MOUSEWHEELDOWN"))
        Finish()
    end)

    button.bindOverlay = overlay
    return overlay
end

--------------------------------------------------------------------------------
-- The banner that says keybind mode is on
--------------------------------------------------------------------------------

function KeyBind:BuildBanner()
    if self.banner then return self.banner end

    local banner = W:CreatePanel(UIParent, {
        name = "PeaversConsumableBarKeyBind",
        width = 300,
        height = 84,
    })
    banner:SetFrameStrata("DIALOG")
    banner:SetClampedToScreen(true)
    banner:Hide()

    -- Escape closes it like any other window - when no button is hovered, since
    -- a hovered button takes Escape for itself.
    tinsert(UISpecialFrames, "PeaversConsumableBarKeyBind")

    local title = Style.Label(banner, "Keybind Mode", Style.Size.label, Style.Alpha.primary)
    title:SetPoint("TOPLEFT", 12, -10)

    local hint = Style.Label(banner,
        "Hover a highlighted button and press a key. Escape over a button clears it.",
        Style.Size.value, Style.Alpha.secondary, { width = 276 })
    hint:SetPoint("TOPLEFT", 12, -28)

    local done = W:CreateButton(banner, "Done", {
        width = 80,
        height = 20,
        onClick = function() KeyBind:Exit() end,
    })
    done:SetPoint("BOTTOMRIGHT", -10, 8)

    -- However it was closed - Done, Escape, or combat - the overlays go with it.
    banner:SetScript("OnHide", function() KeyBind:Exit() end)
    banner:RegisterEvent("PLAYER_REGEN_DISABLED")
    banner:SetScript("OnEvent", function(frame) frame:Hide() end)

    self.banner = banner
    return banner
end

--------------------------------------------------------------------------------
-- Entering and leaving
--------------------------------------------------------------------------------

--- Light up the slot buttons for binding. Switches the keybind buttons on if
--- they were off: asking to bind them is asking to have them.
function KeyBind:Enter()
    if InCombatLockdown() then
        Utils.Print(PCBar, "Keys cannot be bound in combat.")
        return
    end

    local config = PCBar.Config
    if config.enabled == false then
        Utils.Print(PCBar, "The bar is switched off. Turn it on in Edit Mode first.")
        return
    end

    if not config.priorityButtons then
        config.priorityButtons = true
        config:Save()
        Utils.Print(PCBar, "Keybind buttons switched on.")
    end

    -- Now rather than after the usual settle delay: the overlays need the
    -- buttons to exist before they can sit on them.
    PCBar.Core:ApplyConfig()
    PCBar.Core:Rescan()

    self.active = true
    Bar:SetBindMode(true)

    for _, button in pairs(Bar.slotButtons) do
        Overlay(button):SetShown(button.slot ~= nil)
    end

    local banner = self:BuildBanner()
    banner:ClearAllPoints()
    banner:SetPoint("BOTTOM", Bar.frame, "TOP", 0, 10)
    banner:Show()
end

function KeyBind:Exit()
    if not self.active then return end
    self.active = false

    for _, button in pairs(Bar.slotButtons) do
        if button.bindOverlay then
            button.bindOverlay:EnableKeyboard(false)
            button.bindOverlay:Hide()
        end
    end

    if self.banner and self.banner:IsShown() then self.banner:Hide() end
    Bar:SetBindMode(false)
end

function KeyBind:Toggle()
    if self.active then
        self:Exit()
    else
        self:Enter()
    end
end

return KeyBind
