-- Ironman Lite: HUD indicator
-- A small "2 / 3" readout of engram backups: red while primed, blue otherwise.
-- Built with Codeware's ink layer access; if anything isn't available it quietly does nothing.

local Ledger = require("ledger")

local Hud = {}

-- raise: how far the indicator moves up while the health and stamina bars are hidden.
-- callDrop: how far it moves down during an active call, to clear the call line.
local POSITIONS = {
    { name = "Under stamina bar", anchor = "TopLeft",    x = 70, y = 215, raise = 95, callDrop = 105 },
    { name = "Above phone", anchor = "BottomLeft", x = 70, y = 470, raise = 0, callDrop = 0 },
    { name = "Right of stamina bar", anchor = "TopLeft", x = 850, y = 160, raise = 0, callDrop = 0 },
}
local RAISE_DELAY = 3 -- seconds the bars must stay hidden before moving up
local IDLE_HIDE_DELAY = 3 -- auto-hide: seconds after combat ends / weapon holstered
local SHOW_AFTER_LOAD = 6 -- auto-hide: seconds the count shows after a load
Hud.POSITIONS = POSITIONS

-- Colours come from the game's own UI theme (the same style the HUD uses), so they glow
-- and follow HUD colour mods. The fixed values are only a fallback if binding fails.
local THEME_STYLE = "base\\gameplay\\gui\\common\\main_colors.inkstyle"
local THEME = { primed = "MainColors.Red", stable = "MainColors.Blue" }
local FALLBACK = {
    primed = { Red = 1.1761, Green = 0.3809, Blue = 0.3476, Alpha = 1.0 },
    stable = { Red = 0.3686, Green = 0.9647, Blue = 1.1000, Alpha = 1.0 },
    johnny = { Red = 0.45, Green = 0.45, Blue = 0.45, Alpha = 0.85 },
}
local themeOk = nil -- nil = untried, true/false after the first attempt

local FONT = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily"

local widget = nil
local window = nil
local lastText, lastMode, lastVisible = nil, nil, nil
local raised = false
local onCall = false
local hiddenFor = 0
local idleFor = 0
local sinceReset = 0
local timer = 0
local failedLogged = false

local function log(msg) spdlog.info("[IronmanLite] HUD: " .. msg) end

local function getHudWindow()
    local ok, result = pcall(function()
        local ink = (GameInstance and GameInstance.GetInkSystem and GameInstance.GetInkSystem())
            or (Game.GetInkSystem and Game.GetInkSystem())
        if not ink then return nil end
        local layer = ink:GetLayer(CName.new("inkHUDLayer"))
        if not layer then return nil end
        return layer:GetVirtualWindow()
    end)
    if ok then return result end
    if not failedLogged then
        failedLogged = true
        log("couldn't reach the HUD layer: " .. tostring(result))
    end
    return nil
end

local function pref(key, default) return Ledger.getPref(key, default) end

-- Offsets are kept per position. Older builds had one pair for all positions: that pair now
-- belongs to whichever position was selected.
function Hud.offset(axis, index)
    index = index or pref("hud_position", 1)
    local legacyDefault = index == pref("hud_position", 1) and pref("hud_nudge_" .. axis, 0) or 0
    return pref(("hud_nudge_%s_%d"):format(axis, index), legacyDefault)
end

function Hud.setOffset(axis, value, index)
    index = index or pref("hud_position", 1)
    Ledger.setPref(("hud_nudge_%s_%d"):format(axis, index), value)
end

local function applyLayout()
    if not widget then return end
    local pos = POSITIONS[pref("hud_position", 1)] or POSITIONS[1]
    local x = pos.x + Hud.offset("x")
    local y = pos.y + Hud.offset("y")
    -- The call line stays put when the bars hide, so during a call don't move up.
    if onCall then
        y = y + (pos.callDrop or 0)
    elseif raised and pref("hud_follow_bars", 1) == 1 then
        y = y - pos.raise
    end
    pcall(function()
        widget:SetAnchor(inkEAnchor[pos.anchor])
        if pos.anchor == "BottomLeft" then
            widget:SetMargin(inkMargin.new({ left = x, top = 0, right = 0, bottom = y }))
        else
            widget:SetMargin(inkMargin.new({ left = x, top = y, right = 0, bottom = 0 }))
        end
    end)
end

local function create()
    window = getHudWindow()
    if not window then return false end
    -- After a CET "Reload all mods" the previous copy's indicator is still on screen: remove it.
    pcall(function()
        for _ = 1, 3 do
            if not window:GetWidgetByPath(BuildWidgetPath({ "IronmanLiteIndicator" })) then break end
            window:RemoveChildByName(CName.new("IronmanLiteIndicator"))
        end
    end)
    local ok, err = pcall(function()
        local t = inkText.new()
        t:SetName(CName.new("IronmanLiteIndicator"))
        t:SetFontFamily(FONT)
        t:SetFontStyle(CName.new("Medium"))
        t:SetFontSize(44)
        t:SetText("")
        t:SetVisible(false)
        t:Reparent(window)
        widget = t
    end)
    if not ok then
        widget = nil
        if not failedLogged then
            failedLogged = true
            log("couldn't create the indicator: " .. tostring(err))
        end
        return false
    end
    lastText, lastMode, lastVisible = nil, nil, nil
    raised, hiddenFor = false, 0
    Hud.relayout()
    log("indicator created.")
    return true
end

local function applyColour(mode)
    if mode ~= "johnny" and themeOk ~= false then
        local ok, err = pcall(function()
            widget:SetStyle(THEME_STYLE)
            widget:BindProperty(CName.new("tintColor"), CName.new(THEME[mode]))
        end)
        if themeOk == nil then
            themeOk = ok
            log(ok and "using the game's theme colours." or ("theme colours unavailable, using fallback: " .. tostring(err)))
        end
        if ok then return end
    end
    pcall(function()
        widget:UnbindProperty(CName.new("tintColor"))
    end)
    pcall(function()
        widget:SetTintColor(HDRColor.new(FALLBACK[mode]))
    end)
end

-- Called after each load: the HUD is rebuilt, so the widget is too.
function Hud.reset()
    idleFor, sinceReset = 0, 0
    if widget then pcall(function() widget:SetVisible(false) end) end
    widget = nil
    window = nil
end

function Hud.relayout()
    applyLayout()
    if widget then
        pcall(function() widget:SetOpacity(pref("hud_brightness", 80) / 100) end)
    end
end

-- state: { visible = bool, text = "2 / 3", mode = "primed" | "stable" | "johnny" }
function Hud.update(delta, getState)
    timer = timer + delta
    if timer < 0.25 then return end
    timer = 0

    local enabled = pref("show_hud", 1) == 1
    local state = getState()
    local visible = enabled and state.visible

    -- Auto-hide (setting 2): only while in combat, primed or with a weapon out, plus a short
    -- linger afterwards and a few seconds after each load.
    sinceReset = sinceReset + 0.25
    if visible and pref("hud_visibility", 2) == 2 then
        idleFor = state.engaged and 0 or (idleFor + 0.25)
        if idleFor >= IDLE_HIDE_DELAY and sinceReset >= SHOW_AFTER_LOAD then
            visible = false
        end
    end

    if not widget then
        if not visible then return end
        if not create() then return end
    end

    pcall(function()
        if visible ~= lastVisible then
            widget:SetVisible(visible)
            lastVisible = visible
        end
        -- Placement is tracked even while hidden, so the indicator reappears in the right spot.
        -- Follow the health/stamina bars: move up once they've been hidden for a moment.
        local barsHidden = state.barsHidden == true
        hiddenFor = barsHidden and (hiddenFor + 0.25) or 0
        local wantRaised = hiddenFor >= RAISE_DELAY
        local wantCall = state.onCall == true
        if wantRaised ~= raised or wantCall ~= onCall then
            raised, onCall = wantRaised, wantCall
            applyLayout()
        end
        if not visible then return end
        if state.text ~= lastText then
            widget:SetText(state.text)
            lastText = state.text
        end
        if state.mode ~= lastMode then
            applyColour(state.mode)
            lastMode = state.mode
        end
    end)
end

return Hud
