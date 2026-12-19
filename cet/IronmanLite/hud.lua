-- Ironman Lite: HUD indicator
-- A small "2 / 3" readout of engram backups: red while primed, blue otherwise.
-- Built with Codeware's ink layer access; if anything isn't available it quietly does nothing.

local Ledger = require("ledger")

local Hud = {}

local POSITIONS = {
    { name = "Under stamina bar", anchor = "TopLeft",    x = 70, y = 215 },
    { name = "Above phone (bottom left)", anchor = "BottomLeft", x = 70, y = 470 },
}
Hud.POSITIONS = POSITIONS

-- Approximations of the HUD theme's red and blue (HDR values, as the game uses).
local COLOR_PRIMED = { Red = 1.1761, Green = 0.3809, Blue = 0.3476, Alpha = 1.0 }
local COLOR_STABLE = { Red = 0.3686, Green = 0.9647, Blue = 1.1000, Alpha = 1.0 }

local FONT = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily"

local widget = nil
local window = nil
local lastText, lastPrimed, lastVisible = nil, nil, nil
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

local function applyLayout()
    if not widget then return end
    local pos = POSITIONS[pref("hud_position", 1)] or POSITIONS[1]
    local x = pos.x + pref("hud_nudge_x", 0)
    local y = pos.y + pref("hud_nudge_y", 0)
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
    lastText, lastPrimed, lastVisible = nil, nil, nil
    applyLayout()
    log("indicator created.")
    return true
end

-- Called after each load: the HUD is rebuilt, so the widget is too.
function Hud.reset()
    if widget then pcall(function() widget:SetVisible(false) end) end
    widget = nil
    window = nil
end

function Hud.relayout()
    applyLayout()
end

-- state: { visible = bool, text = "2 / 3", primed = bool }
function Hud.update(delta, getState)
    timer = timer + delta
    if timer < 0.25 then return end
    timer = 0

    local enabled = pref("show_hud", 1) == 1
    local state = getState()
    local visible = enabled and state.visible

    if not widget then
        if not visible then return end
        if not create() then return end
    end

    pcall(function()
        if visible ~= lastVisible then
            widget:SetVisible(visible)
            lastVisible = visible
        end
        if not visible then return end
        if state.text ~= lastText then
            widget:SetText(state.text)
            lastText = state.text
        end
        if state.primed ~= lastPrimed then
            widget:SetTintColor(HDRColor.new(state.primed and COLOR_PRIMED or COLOR_STABLE))
            lastPrimed = state.primed
        end
    end)
end

return Hud
