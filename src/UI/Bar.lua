local _, PCBar = ...

--------------------------------------------------------------------------------
-- Bar
--
-- The frame the buttons live on: where it sits, how the buttons are arranged on
-- it, and when it is on screen.
--
-- VISIBILITY IS A STATE DRIVER, NOT A SCRIPT. The bar shows in combat by
-- default, but a player can choose to hide it there (or show it only there),
-- and a secure button cannot be hidden by Lua once combat has started. So the rule is handed to the secure environment as a macro
-- conditional and the client applies it, in combat or out, without this addon
-- running at the moment it happens.
--
-- THE BUTTON POOL ONLY EVER GROWS. Releasing a button leaves the frame in place
-- for the next refresh to claim. Frames cannot be destroyed in WoW, so a pool
-- that shrank would leak a frame per bag change; this one costs one frame per
-- consumable the player has ever carried in a session.
--
-- SLOT BUTTONS COME FIRST. With the keybind buttons switched on, Healing, Mana,
-- Drink and Food lead the bar, in that order, ahead of whatever the bags hold.
-- They are not pooled: each has a fixed frame name for a key binding to point
-- at, so each is built once and kept.
--
-- IDLE COST IS ZERO. There is no OnUpdate anywhere in this addon. The cooldown
-- sweep is a Cooldown widget, which the client animates itself, and everything
-- else is driven by bag events.
--------------------------------------------------------------------------------

local Button = PCBar.Button

local Bar = {}
PCBar.Bar = Bar

Bar.buttons = {}
Bar.items = {}
-- Every Button on the bar right now, slot buttons first, in layout order.
Bar.placed = {}
-- slot key -> Button, built the first time its slot is switched on.
Bar.slotButtons = {}
Bar.unlocked = false

local PADDING = 2
local MIN_SIZE = 40

local BACKDROP = {
    bgFile = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Buttons\\WHITE8x8",
    edgeSize = 1,
}

-- What each visibility mode means to the secure environment. "show" with no
-- condition is still registered rather than skipped, so there is one code path
-- and no chance of a stale driver from a previous setting surviving a change.
local VISIBILITY = {
    always = "show",
    outOfCombat = "[combat] hide; show",
    inCombat = "[combat] show; hide",
}

Bar.VISIBILITY_MODES = {
    { value = "always",      label = "Always" },
    { value = "outOfCombat", label = "Only out of combat" },
    { value = "inCombat",    label = "Only in combat" },
}

Bar.ORIENTATIONS = {
    { value = "horizontal", label = "Rows (fills sideways, then wraps)" },
    { value = "vertical",   label = "Columns (fills vertically, then wraps)" },
}

Bar.GROW_X = {
    { value = "RIGHT", label = "To the right" },
    { value = "LEFT",  label = "To the left" },
}

Bar.GROW_Y = {
    { value = "DOWN", label = "Downwards" },
    { value = "UP",   label = "Upwards" },
}

--------------------------------------------------------------------------------
-- Construction
--------------------------------------------------------------------------------

function Bar:Initialize()
    if self.frame then return self.frame end

    local frame = CreateFrame("Frame", "PeaversConsumableBarFrame", UIParent,
        "BackdropTemplate")
    frame:SetSize(MIN_SIZE, MIN_SIZE)
    frame:SetPoint("BOTTOM", UIParent, "BOTTOM", 0, 240)
    frame:SetBackdrop(BACKDROP)
    frame:SetClampedToScreen(true)
    frame:SetMovable(true)
    -- Off until the bar is being positioned. The frame is larger than the
    -- buttons on it and invisible unless a background is turned on, so a
    -- mouse-enabled container would quietly swallow clicks aimed at whatever is
    -- behind it. Hover is detected from the buttons and checked against the
    -- frame's rectangle, neither of which needs the mouse enabled here.
    frame:EnableMouse(false)

    -- Only visible while the bar is unlocked, so an empty or still-loading bar
    -- can be found and dragged. The buttons carry their own borders the rest of
    -- the time.
    local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    hint:SetPoint("CENTER")
    hint:SetText("Consumable Bar")
    hint:Hide()
    self.hint = hint

    self.frame = frame
    self:ApplyChrome()
    return frame
end

--------------------------------------------------------------------------------
-- Hover fade
--
-- Checked against the frame rectangle rather than tracked as a count of enters
-- and leaves. Moving the cursor from the bar onto one of its own buttons fires
-- a leave on the bar and an enter on the button, and the reverse on the way
-- back; counting those correctly across a wrapped grid is more bookkeeping than
-- asking the frame where the cursor is.
--------------------------------------------------------------------------------

function Bar:SetHovered(hovered)
    if hovered then
        self.hovered = true
        self:ApplyAlpha()
        return
    end

    -- Deferred a frame: at the moment a leave fires the cursor may already be
    -- over a sibling button, and IsMouseOver on the parent is only correct once
    -- the move has settled.
    C_Timer.After(0, function()
        if not self.frame then return end
        self.hovered = self.frame:IsMouseOver() and true or false
        self:ApplyAlpha()
    end)
end

function Bar:ApplyAlpha()
    local config = PCBar.Config
    if not self.frame then return end

    if self:IsPositioning() or self.bindMode then
        self.frame:SetAlpha(1)
        return
    end

    local base = config.barAlpha or 1
    local idle = config.fadeAlpha or base
    self.frame:SetAlpha(self.hovered and base or math.min(base, idle))
end

--------------------------------------------------------------------------------
-- Chrome
--------------------------------------------------------------------------------

function Bar:ApplyChrome()
    local config = PCBar.Config
    if not self.frame then return end

    local bg = config.bgColor or { r = 0, g = 0, b = 0 }

    -- Unlocked always paints the backdrop, whatever the setting says: an
    -- invisible frame is one you cannot find to drag, and with no consumables in
    -- the bags there are no buttons to aim at either.
    local painted = self:IsPositioning() or config.showFrameBackground
    self.frame:SetBackdropColor(bg.r, bg.g, bg.b, painted and (config.bgAlpha or 0.8) or 0)
    self.frame:SetBackdropBorderColor(1, 1, 1, self:IsPositioning() and 0.4 or 0)
    self.frame:SetFrameStrata(config.frameStrata or "MEDIUM")
    self.frame:EnableMouse(self:IsPositioning())
    self:ApplyAlpha()
end

--------------------------------------------------------------------------------
-- Position
--
-- THE BAR IS PINNED BY THE CORNER IT GROWS FROM. Grow left and the right-hand
-- end stays where it was put; grow up and the bottom does. The frame resizes to
-- fit its buttons, so whichever corner it is anchored by is the edge that holds
-- still, and an anchor chosen separately from the growth (a drag saves whatever
-- corner it likes) would mean "grow left" only reordered the buttons while the
-- bar still grew rightwards from its left end.
--------------------------------------------------------------------------------

--- Which corner of its own frame the grid is built out from, and which way one
--- step along each axis moves. Growing left means starting at the right-hand
--- corner and stepping backwards, which is the same thing said twice - hence
--- deriving both from one answer rather than letting them disagree.
--- @return string corner, number stepX, number stepY
local function GrowthFrom(config)
    local toLeft = config.growX == "LEFT"
    local toUp = config.growY == "UP"

    return (toUp and "BOTTOM" or "TOP") .. (toLeft and "RIGHT" or "LEFT"),
        toLeft and -1 or 1,
        toUp and 1 or -1
end
Bar.GrowthFrom = GrowthFrom

--- Re-anchor the frame by its growth corner, against the same corner of the
--- screen, without moving it. Reads where the frame is now, so it works on a
--- position saved by any corner: a drag, Edit Mode, or an older build.
--- @return boolean whether the frame had a rectangle to read
function Bar:PinToGrowthCorner()
    local config = PCBar.Config
    local frame = self.frame

    local left, right = frame:GetLeft(), frame:GetRight()
    local top, bottom = frame:GetTop(), frame:GetBottom()
    if not (left and right and top and bottom) then return false end

    local corner = GrowthFrom(config)
    local scale = frame:GetScale() or 1
    local x = config.growX == "LEFT" and (right * scale - UIParent:GetRight())
        or (left * scale - UIParent:GetLeft())
    local y = config.growY == "UP" and (bottom * scale - UIParent:GetBottom())
        or (top * scale - UIParent:GetTop())

    config.framePoint = corner
    config.frameRelativePoint = corner
    config.frameX = x
    config.frameY = y

    frame:ClearAllPoints()
    frame:SetPoint(corner, UIParent, corner, x, y)
    return true
end

function Bar:ApplyPosition()
    local config = PCBar.Config
    if not self.frame then return end

    self.frame:ClearAllPoints()
    self.frame:SetPoint(
        config.framePoint or "BOTTOM",
        UIParent,
        config.frameRelativePoint or config.framePoint or "BOTTOM",
        config.frameX or 0,
        config.frameY or 240)

    -- A position saved by any other corner is converted where it stands, once:
    -- the bar does not move, and from then on it grows away from that corner.
    local corner = GrowthFrom(config)
    if config.framePoint ~= corner
        or (config.frameRelativePoint or config.framePoint) ~= corner then
        if self:PinToGrowthCorner() then config:Save() end
    end
end

--- Store where the bar was just dropped, by its growth corner.
function Bar:SavePosition()
    if self:PinToGrowthCorner() then PCBar.Config:Save() end
end

--- Unlocked for dragging, or held open by Edit Mode. Either way the bar is on
--- screen and painted, because a bar that hides in combat or hides when the
--- bags are empty has no handle to grab at the moment you want to place it.
function Bar:IsPositioning()
    return (self.unlocked or self.editMode) and true or false
end

--- Edit Mode owns the drag while it is open, through its own overlay, so this
--- forces the bar visible but leaves the drag handlers off - two systems
--- answering one drag is one of them losing.
function Bar:SetEditModeActive(active)
    self.editMode = active and true or false
    if not self.frame then return end

    self.frame:RegisterForDrag()
    self.frame:SetScript("OnDragStart", nil)
    self.frame:SetScript("OnDragStop", nil)

    self.hint:SetShown(self:IsPositioning())
    self:ApplyChrome()
    self:ApplyVisibility()
end

function Bar:SetUnlocked(unlocked)
    self.unlocked = unlocked and true or false
    if not self.frame then return end

    if self.unlocked and not self.editMode then
        self.frame:RegisterForDrag("LeftButton")
        self.frame:SetScript("OnDragStart", function(frame) frame:StartMoving() end)
        self.frame:SetScript("OnDragStop", function(frame)
            frame:StopMovingOrSizing()
            self:SavePosition()
            self:ApplyPosition()
        end)
    else
        self.frame:RegisterForDrag()
        self.frame:SetScript("OnDragStart", nil)
        self.frame:SetScript("OnDragStop", nil)
    end

    self.hint:SetShown(self:IsPositioning())
    self:ApplyChrome()
    self:ApplyVisibility()
end

function Bar:ToggleUnlocked()
    self:SetUnlocked(not self.unlocked)
    return self.unlocked
end

--------------------------------------------------------------------------------
-- Visibility
--------------------------------------------------------------------------------

function Bar:ApplyVisibility()
    local config = PCBar.Config
    if not self.frame then return end

    -- Switched off beats every other rule below, Edit Mode included. A player
    -- who has said they do not want this bar should not have it reappear
    -- because they opened Edit Mode to move something else - the checkbox in
    -- the dialog is how they get it back, not the bar turning up uninvited.
    if config.enabled == false then
        UnregisterStateDriver(self.frame, "visibility")
        self.frame:Hide()
        return
    end

    -- While it is being positioned, or keys are being bound to it, the bar stays
    -- on screen whatever the rule says, and whether or not there is anything in
    -- the bags to put on it.
    if self:IsPositioning() or self.bindMode then
        UnregisterStateDriver(self.frame, "visibility")
        self.frame:Show()
        return
    end

    if #self.placed == 0 and config.hideWhenEmpty ~= false then
        UnregisterStateDriver(self.frame, "visibility")
        -- Safe even mid-combat: the bar frame itself is unprotected, and with no
        -- items on it there is no secure button to take down with it.
        self.frame:Hide()
        return
    end

    RegisterStateDriver(self.frame, "visibility",
        VISIBILITY[config.visibility] or VISIBILITY.always)
end

--------------------------------------------------------------------------------
-- Layout
--------------------------------------------------------------------------------

function Bar:AcquireButton(index)
    local button = self.buttons[index]
    if button then return button end

    button = Button.New(self.frame, index, function(hovered)
        self:SetHovered(hovered)
    end)
    self.buttons[index] = button
    return button
end

function Bar:AcquireSlotButton(slot)
    local button = self.slotButtons[slot.key]
    if button then return button end

    button = Button.New(self.frame, 0, function(hovered)
        self:SetHovered(hovered)
    end, slot.button)
    self.slotButtons[slot.key] = button
    return button
end

-- The separator between the keybind buttons and the items. Light grey rather
-- than the border colour: the default border is black, and a black hairline on
-- a bar with no background is invisible on most of the world.
local SEPARATOR_THICKNESS = 2
local SEPARATOR_COLOR = { 1, 1, 1, 0.45 }

Bar.SEPARATORS = {
    { value = "none", label = "None" },
    { value = "line", label = "Line  |" },
    { value = "dash", label = "Dash  -" },
}

--- The separator's length along the way the buttons fill, and across it. A
--- line runs across the row, a little taller than the buttons so it reads as a
--- divider rather than one more button edge; a dash runs along it.
--- @return number|nil along, number|nil across
local function SeparatorShape(config, size)
    if config.prioritySeparator == "line" then
        return SEPARATOR_THICKNESS, math.floor(size * 1.2 + 0.5)
    end
    if config.prioritySeparator == "dash" then
        return math.max(6, math.floor(size * 0.35 + 0.5)), SEPARATOR_THICKNESS
    end
    return nil, nil
end
Bar.SeparatorShape = SeparatorShape

--- Place the buttons and size the frame around them.
---
--- The frame is resized to fit its buttons, and the buttons are anchored from
--- whichever of its corners the growth settings name. Bar:ApplyPosition pins the
--- frame to the screen by that same corner, so that corner is the edge that
--- stays still as the number of consumables changes.
---
--- Walked one button at a time along the fill direction, so the separator after
--- the keybind buttons can take up room of its own: everything after it on the
--- same line moves along by its width. It does not count towards Buttons Per
--- Line, and it is left out when the keybind buttons end exactly at a wrap,
--- where the new line already separates them.
function Bar:Layout()
    local config = PCBar.Config
    local size = config.buttonSize or 36
    local spacing = config.buttonSpacing or 2
    local perLine = math.max(1, config.buttonsPerLine or 12)
    local count = #self.placed
    local vertical = config.orientation == "vertical"

    local corner, stepX, stepY = GrowthFrom(config)

    local along, across = SeparatorShape(config, size)
    local separatorAfter = along and (self.separatorAfter or 0) or 0
    local padding = config.separatorPadding or 4

    -- Offsets from the growth corner: `a` along the fill direction, `l` across
    -- it, from line to line.
    local function Place(region, a, l)
        local x, y
        if vertical then x, y = l, a else x, y = a, l end
        region:ClearAllPoints()
        region:SetPoint(corner, self.frame, corner, stepX * (PADDING + x), stepY * (PADDING + y))
    end

    local cursor, line, inLine, longest = 0, 0, 0, 0
    local separator

    for index = 1, count do
        if inLine == perLine then
            line, cursor, inLine = line + 1, 0, 0
        end

        local button = self.placed[index]
        if button then Place(button.frame, cursor, line * (size + spacing)) end

        cursor = cursor + size + spacing
        inLine = inLine + 1
        longest = math.max(longest, cursor - spacing)

        if along and across and index == separatorAfter and index < count and inLine < perLine then
            -- The padding stands in for the spacing on both sides of it.
            local start = cursor - spacing + padding
            separator = {
                a = start,
                l = line * (size + spacing) + math.floor((size - across) / 2),
            }
            cursor = start + along + padding
        end
    end

    if separator and along and across then
        if not self.separator then
            self.separator = self.frame:CreateTexture(nil, "ARTWORK")
            self.separator:SetColorTexture(SEPARATOR_COLOR[1], SEPARATOR_COLOR[2],
                SEPARATOR_COLOR[3], SEPARATOR_COLOR[4])
        end
        if vertical then
            self.separator:SetSize(across, along)
        else
            self.separator:SetSize(along, across)
        end
        Place(self.separator, separator.a, separator.l)
        self.separator:Show()
    elseif self.separator then
        self.separator:Hide()
    end

    local lines = count > 0 and line + 1 or 0
    local crossExtent = lines > 0 and (lines * size + (lines - 1) * spacing) or 0

    local width, height
    if vertical then
        width, height = crossExtent, longest
    else
        width, height = longest, crossExtent
    end

    self.frame:SetSize(
        math.max(MIN_SIZE, width + PADDING * 2),
        math.max(MIN_SIZE, height + PADDING * 2))
end

--------------------------------------------------------------------------------
-- Contents
--------------------------------------------------------------------------------

--- Hand the bar a fresh set of items. Only ever called out of combat: every
--- call below either rewrites a secure attribute or shows a protected frame.
--- @param items table scanner entries, already ordered
function Bar:Apply(items)
    self:Initialize()
    local config = PCBar.Config
    local Priority = PCBar.Priority
    self.items = items

    local placed, active = {}, {}

    local slots = (Priority and config.enabled ~= false) and Priority.ActiveSlots(config) or {}
    for _, slot in ipairs(slots) do
        local button = self:AcquireSlotButton(slot)
        button:Layout(config)
        button:SetSlot(slot, Priority.current[slot.key] or {})
        placed[#placed + 1] = button
        active[slot.key] = true
    end

    for key, button in pairs(self.slotButtons) do
        if not active[key] then button:Release() end
    end

    for index = 1, #items do
        local button = self:AcquireButton(index)
        button:Layout(config)
        button:SetItem(items[index])
        placed[#placed + 1] = button
    end

    for index = #items + 1, #self.buttons do
        self.buttons[index]:Release()
    end

    self.placed = placed
    -- Where the separator goes: after the last keybind button, and only when
    -- there is an item after it to separate it from.
    self.separatorAfter = (#slots > 0 and #items > 0) and #slots or 0

    self:Layout()
    self:ApplyChrome()
    self:ApplyPosition()
    self:ApplyVisibility()
end

--- Re-apply the appearance settings without touching what is on the buttons.
--- Used when a setting changes, which may happen in combat; nothing it calls is
--- protected.
function Bar:ApplyConfig()
    if not self.frame then return end

    -- Switched off, the slot buttons are emptied as well as hidden, so a key
    -- bound to one does nothing rather than using an item off a bar the player
    -- turned off. Switching back on rescans, which fills them again.
    if PCBar.Config.enabled == false then
        for _, button in pairs(self.slotButtons) do button:Release() end
        self.placed = {}
        self.separatorAfter = 0
    end

    for _, button in ipairs(self.placed) do
        button:Layout(PCBar.Config)
    end

    self:Layout()
    self:ApplyChrome()
    self:ApplyPosition()
    self:ApplyVisibility()
end

--- Counts and cooldown sweeps. Safe in combat, and the only thing that runs
--- while the player is fighting.
function Bar:Refresh()
    for _, button in ipairs(self.placed) do
        button:Refresh()
    end
end

--- After a key binding changes. Safe in combat.
function Bar:RefreshHotkeys()
    for _, button in pairs(self.slotButtons) do
        button:RefreshHotkey()
    end
end

--- Keybind mode keeps the bar on screen and at full opacity, as positioning
--- does, without the drag handle or the painted backdrop.
function Bar:SetBindMode(active)
    self.bindMode = active and true or false
    self:ApplyAlpha()
    self:ApplyVisibility()
end

return Bar
