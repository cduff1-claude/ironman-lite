-- Ironman Lite: fast travel restrictions
--
-- Per difficulty (the run's "ft" value):
--   0 Allowed     vanilla.
--   1 Metro only  DataTerms can't be used for fast travel and their map icons are hidden.
--                 NCART stations work as normal, including their fast travel option.
--   2 Disabled    no fast travel from DataTerms or NCART stations; DataTerm icons hidden.
--                 Riding the NCART is still fine.
--
-- Nothing here is saved: icons are hidden by not putting them on the map, without touching
-- which DataTerms V has discovered, so they come back if the rule is relaxed or the mod removed.
-- Teleports the mod can't attribute to a DataTerm or station menu (quests, the NCART ride's own
-- skip) are allowed and logged, so nothing story-critical can be blocked by mistake.

local Run = require("run")
local GameHUD = require("lib/GameHUD")

local FastTravel = {}

local SUBWAY = 1             -- EFastTravelDeviceType.SubwayGate
local MENU_WINDOW = 120      -- seconds a menu opening stays attributed to its device

local lastOrigin = nil       -- device type that opened the fast travel map, and when
local lastOriginAt = 0
local appliedMode = nil

local function log(msg) spdlog.info("[IronmanLite] " .. msg) end

local function mode() return Run.fastTravelMode() end

local function isSubway(point)
    local ok, yes = pcall(function() return point:IsSubway() end)
    return ok and yes
end

local function hideIcon(point)
    return mode() >= 1 and not isSubway(point)
end

local function blockedMessage(fromSubway)
    if mode() >= 2 then
        return "Relic: Fast travel is off on this difficulty. Ride the NCART instead."
    end
    if not fromSubway then
        return "Relic: DataTerm fast travel is off on this difficulty. NCART stations still run."
    end
end

local function ftSystem()
    return Game.GetScriptableSystemsContainer():Get(CName.new("FastTravelSystem"))
end

-- DataTerm icons kept off the map by this mod, by fast travel point record.
local hidden = {}

local function key(point)
    local ok, k = pcall(function() return tostring(point:GetPointRecord()) end)
    return ok and k or nil
end

-- Puts DataTerm icons on the map or takes them off to match the current rule.
function FastTravel.refresh()
    local m = mode()
    if m == appliedMode then return end
    appliedMode = m
    local ok, err = pcall(function()
        local sys = ftSystem()
        for _, point in ipairs(sys:GetFastTravelPoints()) do
            local k = key(point)
            if k and not isSubway(point) then
                if m >= 1 and not hidden[k] then
                    sys:UnregisterMappin(point)
                    hidden[k] = true
                elseif m == 0 and hidden[k] then
                    hidden[k] = nil
                    sys:RegisterMappin(point)
                end
            end
        end
    end)
    if not ok then log("Couldn't update DataTerm map icons: " .. tostring(err)) end
end

function FastTravel.init()
    -- Map icons: skip DataTerms while they're restricted.
    Override("FastTravelSystem", "RegisterMappin", function(this, point, wrapped)
        if hideIcon(point) then
            local k = key(point)
            if k then hidden[k] = true end
            return
        end
        wrapped(point)
    end)

    -- DataTerms and NCART gates both open the fast travel map through this action.
    Override("DataTermControllerPS", "OnOpenWorldMapAction", function(this, evt, wrapped)
        local kind = 0
        pcall(function() kind = EnumInt(this:GetFastravelDeviceType()) end)
        local msg = blockedMessage(kind == SUBWAY)
        if msg then
            GameHUD.ShowWarning(msg, 6)
            log(("Fast travel map blocked (%s, rule %d)."):format(kind == SUBWAY and "NCART station" or "DataTerm", mode()))
            return EntityNotificationType.DoNotNotifyEntity
        end
        lastOrigin, lastOriginAt = kind, os.time()
        return wrapped(evt)
    end)

    -- Closing the fast travel map ends the attribution.
    pcall(Observe, "UISystem", "OnExitFastTravelMenu", function() lastOrigin = nil end)

    -- Safety net at the teleport itself.
    Override("FastTravelSystem", "OnPerformFastTravelRequest", function(this, request, wrapped)
        local m = mode()
        local fromMenu = lastOrigin ~= nil and os.time() - lastOriginAt <= MENU_WINDOW
        local fromSubway = lastOrigin == SUBWAY
        lastOrigin = nil
        if m > 0 and fromMenu then
            local toSubway = isSubway(request.pointData)
            local msg
            if m >= 2 then
                msg = "Relic: Fast travel is off on this difficulty. Ride the NCART instead."
            elseif not fromSubway then
                msg = "Relic: DataTerm fast travel is off on this difficulty. NCART stations still run."
            elseif not toSubway then
                msg = "Relic: Metro fast travel only goes between NCART stations on this difficulty."
            end
            if msg then
                GameHUD.ShowWarning(msg, 6)
                log(("Fast travel blocked at the teleport (rule %d, from %s, to %s)."):format(
                    m, fromSubway and "station" or "DataTerm", toSubway and "station" or "elsewhere"))
                return
            end
        elseif m > 0 then
            log(("Fast travel not from a DataTerm or station menu allowed (rule %d, to %s)."):format(
                m, isSubway(request.pointData) and "station" or "elsewhere"))
        end
        wrapped(request)
    end)
end

local tickTimer = 0
function FastTravel.tick(delta)
    tickTimer = tickTimer + delta
    if tickTimer < 1 then return end
    tickTimer = 0
    FastTravel.refresh()
end

-- A save is loading: the game puts the icons back itself (through RegisterMappin above).
function FastTravel.reset()
    appliedMode = nil
    lastOrigin = nil
    hidden = {}
end

return FastTravel
