-- Ironman Lite: autodrive restrictions
--
-- Per difficulty (the run's "ad" value):
--   0 Allowed              vanilla.
--   1 Delamain cabs only   V's own vehicles won't drive themselves; Delamain cabs still run.
--   2 Disabled             no autodrive, and Delamain cabs won't take a destination.
--
-- Autodrive also switches off random combat events on the road and blocks saving, so this
-- puts the drive's risks back. Quest and scene driving doesn't use this system.

local Run = require("run")
local GameHUD = require("lib/GameHUD")

local Autodrive = {}

local function log(msg) spdlog.info("[IronmanLite] " .. msg) end
local function mode() return Run.autodriveMode() end

local MSG_OWN = "Relic: Autodrive is off on this difficulty."
local MSG_CAB = "Relic: Delamain cabs are off on this difficulty."

local lastWarned = 0
local function warn(msg)
    if os.time() - lastWarned < 3 then return end
    lastWarned = os.time()
    GameHUD.ShowWarning(msg, 5)
end

local function isCabRide(sys)
    local ok, yes = pcall(function() return sys:GetAutodriveEnabled() and sys:GetAutodriveIsDelamain() end)
    return ok and yes
end

function Autodrive.init()
    -- The game's single availability check: drives the button prompt, the enable request
    -- for V's own vehicles, and stops a drive already running when it turns false.
    -- A Delamain ride in progress is left alone unless cabs are off too.
    Override("AutoDriveSystem", "GetAutodriveAvailable", function(this, wrapped)
        local m = mode()
        if m >= 2 or (m == 1 and not isCabRide(this)) then return false end
        return wrapped()
    end)

    -- Explains the refusal when V tries to switch it on.
    Override("AutoDriveSystem", "OnEnableAutoDriveRequest", function(this, request, wrapped)
        local m = mode()
        local cab = request.isDelamain
        if m >= 2 or (m == 1 and not cab) then
            warn(cab and MSG_CAB or MSG_OWN)
            log(("Autodrive blocked (%s, rule %d)."):format(cab and "Delamain cab" or "own vehicle", m))
            return
        end
        wrapped(request)
    end)

    -- Cabs off: the map in a cab behaves like the normal map, so no destination can be confirmed.
    Override("WorldMapMenuGameController", "IsDelamainTaxiEnabled", function(this, wrapped)
        if mode() >= 2 then return false end
        return wrapped()
    end)

    -- Safety net for a cab start from anywhere else.
    Override("DelamainTaxiSystem", "OnStartDelamainTaxiRequest", function(this, request, wrapped)
        if mode() >= 2 then
            warn(MSG_CAB)
            log("Delamain cab start blocked (rule 2).")
            return
        end
        wrapped(request)
    end)
end

return Autodrive
