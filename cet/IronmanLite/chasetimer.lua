-- Ironman Lite: police chase countdown
--
-- Once the police lose sight of V the stars go grey (searching), then blink, and the chase ends
-- when the blinking runs out. Both phases are timers in the game's delay system, so the time
-- left can be read exactly: searching time left + the blinking time, or blinking time left.
-- Shown under the wanted stars during any chase, whatever the difficulty.

local Ledger = require("ledger")
local Config = require("config")

local ChaseTimer = {}

local NAME = "IronmanLiteChaseTimer"
local FONT = "base\\gameplay\\gui\\fonts\\raj\\raj.inkfontfamily"
local THEME_STYLE = "base\\gameplay\\gui\\common\\main_colors.inkstyle"
local FALLBACK = { Red = 1.1761, Green = 0.3809, Blue = 0.3476, Alpha = 1.0 }
-- Under the wanted stars, below the minimap (top right). Adjustable with the offsets.
-- Measured on a 3440 x 1440 screen: a box under the stars, text left-aligned with them.
local BASE_X, BASE_Y = 287, 405
local BOX_W, BOX_H = 191, 40
local FONT_SIZE = 30

local widget = nil   -- holder, positioned and shown/hidden
local label = nil    -- its text
local lastText, lastVisible = nil, nil
local timer = 0
local loggedFailure = false

local function log(msg) spdlog.info("[IronmanLite] Chase timer: " .. msg) end
local function pref(k, d) return Ledger.getPref(k, d) end

-- Script fields may be exposed with or without their "m_" prefix.
local function field(obj, name)
    local ok, v = pcall(function() return obj[name] end)
    if ok and v ~= nil then return v end
    ok, v = pcall(function() return obj["m_" .. name] end)
    if ok then return v end
end

local function remaining(delays, id)
    if not id then return 0 end
    local ok, t = pcall(function() return delays:GetRemainingDelayTime(id) end)
    if ok and type(t) == "number" and t > 0 then return t end
    return 0
end

-- Test builds: one line in the log and CET console whenever what the countdown sees changes.
local lastDiag = nil
local lastPhase = nil
local function diag(text)
    if not Config.DEV or text == lastDiag then return end
    lastDiag = text
    log(text)
    pcall(Ledger.debug, "Chase timer: " .. text)
end

local function readField(obj, name)
    local v = field(obj, name)
    if v == nil then diag("can't read " .. name) end
    return v
end

-- Seconds until the chase ends (the full length while V is seen), or nil when there's no chase.
function ChaseTimer.secondsLeft()
    local ok, result = pcall(function()
        local prevention = Game.GetScriptableSystemsContainer():Get(CName.new("PreventionSystem"))
        if not prevention then diag("no police system") return nil end
        if not prevention:IsChasingPlayer() then diag("no chase") return nil end
        if field(prevention, "forceEternalGreyStars") then diag("quest holds grey stars") return nil end
        local delays = Game.GetDelaySystem()
        local searching = remaining(delays, readField(prevention, "searchingStatusDelayID"))
        local blinking = remaining(delays, readField(prevention, "blinkingStatusDelayID"))
        local star = "?"
        pcall(function() star = tostring(prevention:GetStarState()) end)
        local phase = ("chase, stars %s, searching %s, blinking %s"):format(star,
            searching > 0 and "running" or "off", blinking > 0 and "running" or "off")
        if phase ~= lastPhase then
            lastPhase = phase
            diag(("%s (%.1fs, %.1fs)"):format(phase, searching, blinking))
        end
        if blinking > 0 then return blinking end
        local soft = false
        pcall(function() soft = Game.GetPreventionSpawnSystem():IsPlayerInSoftDeescalationTrigger() end)
        local function flat(key, default)
            local v = nil
            pcall(function() v = TweakDB:GetFlat(key) end)
            return type(v) == "number" and v or default
        end
        local heat = field(prevention, "preventionDataTable") -- the current star level's record
        local blinkTime = 4.0
        if soft then
            blinkTime = flat("PreventionSystem.setup.softDeescalationUIStarsBlinkingDurationSeconds", 4.0)
        else
            pcall(function() blinkTime = heat:StateBlinkingStarTime() end)
        end
        -- Still searching: the blinking phase follows in full.
        if searching > 0 then return searching + blinkTime end
        -- Seen (solid stars): show the full time the chase will take once V gets out of sight.
        local greyTime = nil
        if soft then
            greyTime = flat("PreventionSystem.setup.softDeescalationUIStarsGreyDurationSeconds", 5.0)
        else
            pcall(function() greyTime = heat:StateGreyStarTime() end)
        end
        if not greyTime or greyTime <= 0 then return nil end
        return greyTime + blinkTime
    end)
    if ok then return result end
    if not loggedFailure then
        loggedFailure = true
        log("couldn't read the police timers: " .. tostring(result))
        if Config.DEV then pcall(Ledger.debug, "Chase timer: error " .. tostring(result)) end
    end
    return nil
end

local function window()
    local ok, w = pcall(function()
        return GameInstance.GetInkSystem():GetLayer(CName.new("inkHUDLayer")):GetVirtualWindow()
    end)
    return ok and w or nil
end

local function layout()
    if not widget then return end
    local ok, err = pcall(function()
        widget:SetAnchor(inkEAnchor.TopRight)
        widget:SetAnchorPoint(Vector2.new({ X = 1.0, Y = 0.0 }))
        widget:SetMargin(inkMargin.new({ left = 0, top = BASE_Y + pref("chase_timer_y", 0),
            right = BASE_X - pref("chase_timer_x", 0), bottom = 0 }))
        widget:SetOpacity(pref("hud_brightness", 80) / 100)
    end)
    if not ok then diag("layout error " .. tostring(err)) end
    pcall(function()
        local w = window()
        local size = w:GetSize()
        diag(("window %.0f x %.0f, margin right %d top %d"):format(size.X, size.Y,
            BASE_X - pref("chase_timer_x", 0), BASE_Y + pref("chase_timer_y", 0)))
    end)
end

-- After a CET "Reload all mods" the previous copy's timer may still be on screen: remove it
-- by name (the old widget itself is never touched).
local leftoverChecked = false
local function removeLeftover(w)
    pcall(function()
        for _ = 1, 3 do
            if not w:GetWidgetByPath(BuildWidgetPath({ NAME })) then break end
            w:RemoveChildByName(CName.new(NAME))
        end
    end)
    leftoverChecked = true
end

local function create()
    local w = window()
    if not w then return false end
    removeLeftover(w)
    local ok, err = pcall(function()
        local box = inkCanvas.new()
        box:SetName(CName.new(NAME))
        box:SetSize(Vector2.new({ X = BOX_W, Y = BOX_H }))
        local t = inkText.new()
        t:SetName(CName.new(NAME .. "_text"))
        t:SetFontFamily(FONT)
        t:SetFontStyle(CName.new("Medium"))
        t:SetFontSize(FONT_SIZE)
        t:SetAnchor(inkEAnchor.CenterLeft)
        t:SetAnchorPoint(Vector2.new({ X = 0.0, Y = 0.5 }))
        t:SetHorizontalAlignment(textHorizontalAlignment.Left)
        t:SetVerticalAlignment(textVerticalAlignment.Center)
        t:SetText("")
        t:Reparent(box)
        box:SetVisible(false)
        -- Coloured once, when made (never re-bound or unbound: see hud.lua).
        local themed = pcall(function()
            t:SetStyle(THEME_STYLE)
            t:BindProperty(CName.new("tintColor"), CName.new("MainColors.Red"))
        end)
        if not themed then pcall(function() t:SetTintColor(HDRColor.new(FALLBACK)) end) end
        box:Reparent(w)
        widget, label = box, t
    end)
    if not ok then
        widget, label = nil, nil
        if not loggedFailure then
            loggedFailure = true
            log("couldn't create the countdown: " .. tostring(err))
            if Config.DEV then pcall(Ledger.debug, "Chase timer: create error " .. tostring(err)) end
        end
        return false
    end
    lastText, lastVisible = nil, nil
    layout()
    diag("countdown created")
    return true
end

-- After each load the HUD is rebuilt: forget the old widget without touching it.
function ChaseTimer.reset()
    widget, label, lastText, lastVisible = nil, nil, nil, nil
end

function ChaseTimer.relayout() layout() end

function ChaseTimer.update(delta)
    timer = timer + delta
    if timer < 0.2 then return end
    timer = 0

    local secs = nil
    if pref("chase_timer", 1) == 1 then secs = ChaseTimer.secondsLeft() end
    local visible = secs ~= nil

    if not widget then
        if not visible then
            if not leftoverChecked then
                local w = window()
                if w then removeLeftover(w) end
            end
            return
        end
        if not create() then return end
    end
    local ok, err = pcall(function()
        if visible ~= lastVisible then
            widget:SetVisible(visible)
            lastVisible = visible
            diag(visible and "shown" or "hidden")
        end
        if visible then
            local total = math.ceil(secs)
            local text = ("%d:%02d"):format(math.floor(total / 60), total % 60)
            if text ~= lastText then
                label:SetText(text)
                lastText = text
            end
        end
    end)
    if not ok then diag("update error " .. tostring(err)) end
end

return ChaseTimer
