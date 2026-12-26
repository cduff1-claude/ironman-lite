-- Ironman Lite: loading log
--
-- Two lines around each piece of work the mod does after a save loads, written straight to
-- loading.log in the mod's folder (opened, written and closed per line, unlike spdlog, which
-- is buffered and loses its last lines in a freeze). A "started" with no "finished" after it
-- means the game froze or crashed during that work. Same format as Adaptive HUD's.

local LoadLog = {}

local FILE = "loading.log"
local KEEP = 40
local trimmed = false

local function trim()
    trimmed = true
    local f = io.open(FILE, "r")
    if not f then return end
    local lines = {}
    for line in f:lines() do lines[#lines + 1] = line end
    f:close()
    if #lines <= KEEP then return end
    f = io.open(FILE, "w")
    if not f then return end
    for i = #lines - KEEP + 1, #lines do f:write(lines[i], "\n") end
    f:close()
end

function LoadLog.write(text)
    pcall(function()
        if not trimmed then trim() end
        local f = io.open(FILE, "a")
        if not f then return end
        f:write(("%s [%.3f] IronmanLite %s\n"):format(os.date("%Y-%m-%d %H:%M:%S"), os.clock(), text))
        f:close()
    end)
end

-- Runs fn between "started <what>" and "finished <what>" (or "finished <what> with an error").
-- Errors are caught here, logged to the CET log, and not passed on.
function LoadLog.wrap(what, fn, ...)
    LoadLog.write("started " .. what)
    local ok, err = pcall(fn, ...)
    if ok then
        LoadLog.write("finished " .. what)
    else
        LoadLog.write("finished " .. what .. " with an error")
        spdlog.error("[IronmanLite] " .. what .. " after load failed: " .. tostring(err))
    end
    return ok
end

return LoadLog
