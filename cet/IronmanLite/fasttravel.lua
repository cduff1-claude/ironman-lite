-- Ironman Lite: fast travel restrictions
--
-- Per difficulty (the run's "ft" value):
--   0 Allowed     vanilla.
--   1 Metro only  no fast travel: DataTerms refuse and their map icons are hidden, and an NCART
--                 station's "Fast travel" choice refuses. "Ride metro" works, and the ride itself
--                 (including skipping to the next station) is untouched.
--   2 Disabled    as above, and the NCART can't be ridden: a station's choices don't appear,
--                 and the gate won't open for V.
--
-- Nothing here is saved: icons are hidden by not putting them on the map, without touching
-- which DataTerms V has discovered, so they come back if the rule is relaxed or the mod removed.
-- Teleports the mod can't attribute to a DataTerm or station menu (quests, the NCART ride's own
-- skip) are allowed and logged, so nothing story-critical can be blocked by mistake.
--
-- How a station works: walking into its gate area sets the fact ue_metro_display_options, which
-- makes a quest offer "Fast travel" and "Ride metro". Fast travel queues an OpenWorldMapDeviceAction
-- on the gate (OnOpenWorldMapAction below); riding opens the gate through FastTravelSystem's
-- OpenLastVisitedFastTravelSubwayGate request.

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

local MSG_OFF = "Relic: Fast travel is off on this difficulty."
local MSG_DATATERM = "Relic: Fast travel is off on this difficulty. Ride the NCART instead."
local MSG_STATION = "Relic: Station fast travel is off on this difficulty. Ride the metro instead."
local MSG_NO_METRO = "Relic: Fast travel and the NCART are off on this difficulty."

local function blockedMessage(fromSubway)
    local m = mode()
    if m >= 2 then return MSG_OFF end
    if m == 1 then return fromSubway and MSG_STATION or MSG_DATATERM end
end

local lastWarned = 0
local function warn(msg)
    if os.time() - lastWarned < 3 then return end
    lastWarned = os.time()
    GameHUD.ShowWarning(msg, 6)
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

    -- Minimap and world pins: each DataTerm also puts its own pin in the world when it streams
    -- in. Skipped while DataTerms are restricted, like their icons on the map.
    Override("DataTerm", "RegisterMappin", function(this, wrapped)
        if mode() >= 1 then
            local kind = SUBWAY
            pcall(function() kind = EnumInt(this:GetFastravelDeviceType()) end)
            if kind ~= SUBWAY then return end
        end
        wrapped()
    end)

    -- DataTerms and NCART gates both open the fast travel map through this action.
    Override("DataTermControllerPS", "OnOpenWorldMapAction", function(this, evt, wrapped)
        local kind = 0
        pcall(function() kind = EnumInt(this:GetFastravelDeviceType()) end)
        local msg = blockedMessage(kind == SUBWAY)
        if msg then
            warn(msg)
            log(("Fast travel map blocked (%s, rule %d)."):format(kind == SUBWAY and "NCART station" or "DataTerm", mode()))
            return EntityNotificationType.DoNotNotifyEntity
        end
        lastOrigin, lastOriginAt = kind, os.time()
        return wrapped(evt)
    end)

    -- Riding disabled: a station's choices never appear (the quest offers them while this fact is
    -- set), and the gate won't open for V if something asks anyway.
    ObserveAfter("DataTerm", "OnAreaEnter", function(this, evt)
        if mode() < 2 then return end
        pcall(function()
            if EnumInt(this:GetFastravelDeviceType()) ~= SUBWAY then return end
            if not evt.componentName or evt.componentName.value ~= "SubwayGateArea" then return end
            local activator = Game.FindEntityByID(evt.activator)
            if not activator or not activator:IsPlayer() then return end
            if Game.GetQuestsSystem():GetFactStr("ue_metro_display_options") == 1 then
                Game.GetQuestsSystem():SetFactStr("ue_metro_display_options", 0)
                warn(MSG_NO_METRO)
                log("NCART station choices removed (rule 2).")
            end
        end)
    end)
    Override("FastTravelSystem", "OnOpenLastVisitedFastTravelSubwayGate", function(this, request, wrapped)
        if mode() >= 2 then
            warn(MSG_NO_METRO)
            log("NCART gate kept shut (rule 2).")
            return
        end
        wrapped(request)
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
            warn(blockedMessage(fromSubway))
            log(("Fast travel blocked at the teleport (rule %d, from %s)."):format(
                m, fromSubway and "station" or "DataTerm"))
            return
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
