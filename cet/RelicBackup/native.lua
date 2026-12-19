-- Relic Backup: bridge to the native plugin (red4ext/plugins/RelicBackup/RelicBackup.dll).
-- Everything degrades gracefully if the plugin is missing: signing falls back to the
-- in-Lua hash and crash forgiveness falls back to the per-run allowance.

local Native = {}

local available = nil
local lastExit = nil

local function call(name, ...)
    local fn = Game[name]
    if not fn then return nil end
    local ok, result = pcall(fn, ...)
    if ok then return result end
    return nil
end

function Native.init()
    local version = call("RelicBackup_Version")
    available = version ~= nil and version ~= ""
    if available then
        lastExit = call("RelicBackup_LastExit") or "unknown"
        spdlog.info(("[RelicBackup] Native plugin %s found. Previous session: %s"):format(version, lastExit))
    else
        spdlog.info("[RelicBackup] Native plugin not found: signing uses the fallback hash, crash forgiveness uses the allowance.")
    end
    return available
end

function Native.isAvailable()
    return available == true
end

-- How the previous game session ended: clean | crash | hang | unknown | first | nil (no plugin)
function Native.lastExit()
    return lastExit
end

function Native.sign(data)
    if not available then return nil end
    local sig = call("RelicBackup_Sign", data)
    if sig == nil or sig == "" then return nil end
    return sig
end

function Native.heartbeat()
    if available then call("RelicBackup_Heartbeat") end
end

return Native
