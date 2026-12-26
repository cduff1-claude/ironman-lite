-- Ironman Lite: external ledger
-- Lives outside the save, in this mod's own SQLite database (db.sqlite3 in the mod folder).
-- Deaths recorded here apply to every save of a run, so reloading never brings a life back.
--
-- Every event is chained to the previous one by a hash. Stage 1 uses a placeholder hash;
-- stage 2 moves signing into the native plugin so the key isn't readable here.

local Native = require("native")

local Ledger = {}

local CHAIN_SALT = "ironmanlite-stage1-placeholder"

-- 32-bit FNV-1a, computed without exceeding Lua's exact integer range.
local function fnv1a(s)
    local h = 2166136261
    for i = 1, #s do
        h = bit32.bxor(h, s:byte(i))
        -- h * 16777619 mod 2^32, where 16777619 = 2^24 + 403
        h = (bit32.lshift(h, 24) + h * 403) % 4294967296
    end
    return string.format("%08x", h)
end

local function payload(prev, runId, ts, kind, level)
    return table.concat({ prev, runId, ts, kind, level }, "|")
end

-- Signed by the native plugin ("n") when it's loaded, otherwise the fallback hash ("f").
local function sign(prev, runId, ts, kind, level)
    local data = payload(prev, runId, ts, kind, level)
    local sig = Native.sign(data)
    if sig then return sig, "n" end
    return fnv1a(CHAIN_SALT .. "|" .. data), "f"
end

-- true = valid, false = broken, nil = can't check here (native signature, plugin missing)
local function checkSig(row, prev)
    local data = payload(prev, row.run_id, row.ts, row.kind, row.level)
    if row.sigtype == "n" then
        local sig = Native.sign(data)
        if not sig then return nil end
        return sig == row.hash
    end
    return fnv1a(CHAIN_SALT .. "|" .. data) == row.hash
end

local KINDS = {
    start = true, death = true, restore = true, flatline = true, forfeit = true, unverified = true,
    forgiven_crash = true, forgiven_hang = true, forgiven_allowance = true,
    difficulty = true, -- level field holds the new difficulty rank
    bought_backup = true, bought_storage = true, paid_act1 = true,
    boss_exempt = true, -- a death to a story boss that didn't use a backup
    setpiece_exempt = true, -- a death in a set piece that didn't use a backup
}

local function exec(sql)
    local rc = db:exec(sql)
    if rc ~= 0 then
        spdlog.error(("[IronmanLite] SQL error %s: %s"):format(tostring(rc), sql))
    end
    return rc == 0
end

function Ledger.init()
    exec([[
        CREATE TABLE IF NOT EXISTS runs (
            run_id      INTEGER PRIMARY KEY,
            created     INTEGER NOT NULL,
            status      TEXT    NOT NULL,
            is_test     INTEGER NOT NULL,
            difficulty  INTEGER NOT NULL,
            start_level INTEGER NOT NULL
        );
    ]])
    exec([[
        CREATE TABLE IF NOT EXISTS events (
            id     INTEGER PRIMARY KEY AUTOINCREMENT,
            run_id INTEGER NOT NULL,
            ts     INTEGER NOT NULL,
            kind   TEXT    NOT NULL,
            level  INTEGER NOT NULL,
            prev   TEXT    NOT NULL,
            hash   TEXT    NOT NULL
        );
    ]])
    -- (armed table columns are checked after it's created below)
    -- Stage 2: signature type column. Older rows used the fallback hash.
    local hasSigType = false
    for row in db:nrows("PRAGMA table_info(events)") do
        if row.name == "sigtype" then hasSigType = true end
    end
    if not hasSigType then
        exec("ALTER TABLE events ADD COLUMN sigtype TEXT NOT NULL DEFAULT 'f'")
    end
    exec([[
        CREATE TABLE IF NOT EXISTS prefs (
            key   TEXT PRIMARY KEY,
            value INTEGER NOT NULL
        );
    ]])
    exec([[
        CREATE TABLE IF NOT EXISTS debug (
            id  INTEGER PRIMARY KEY AUTOINCREMENT,
            ts  INTEGER NOT NULL,
            msg TEXT    NOT NULL
        );
    ]])
    -- Leaving while primed only by police stars: settled when a save of that run next loads.
    exec([[
        CREATE TABLE IF NOT EXISTS wanted_exit (
            run_id     INTEGER PRIMARY KEY,
            stars      INTEGER NOT NULL,
            difficulty INTEGER NOT NULL,
            bought     INTEGER NOT NULL,
            level      INTEGER NOT NULL,
            ts         INTEGER NOT NULL
        );
    ]])
    -- Arming state survives a crash or a killed process: the next launch reads it.
    exec([[
        CREATE TABLE IF NOT EXISTS armed (
            id         INTEGER PRIMARY KEY CHECK (id = 1),
            run_id     INTEGER NOT NULL,
            difficulty INTEGER NOT NULL,
            bought     INTEGER NOT NULL,
            level      INTEGER NOT NULL,
            ts         INTEGER NOT NULL
        );
    ]])
    Ledger._ensureArmedColumns()
end

-- Test-build diagnostics. Written straight to the database, so they survive the game being
-- killed (CET's own log file is lost then).
function Ledger.debug(msg)
    local safe = tostring(msg):gsub("'", "''")
    exec(("INSERT INTO debug (ts, msg) VALUES (%d, '%s')"):format(os.time(), safe))
    exec("DELETE FROM debug WHERE id <= (SELECT MAX(id) FROM debug) - 500")
end

local function ensureArmedColumns()
    local cols = {}
    for row in db:nrows("PRAGMA table_info(armed)") do cols[row.name] = true end
    if not cols.combat then exec("ALTER TABLE armed ADD COLUMN combat INTEGER NOT NULL DEFAULT 1") end
    if not cols.stars then exec("ALTER TABLE armed ADD COLUMN stars INTEGER NOT NULL DEFAULT 0") end
    if not cols.allowance then exec("ALTER TABLE armed ADD COLUMN allowance INTEGER NOT NULL DEFAULT 0") end
    if not cols.closed then exec("ALTER TABLE armed ADD COLUMN closed INTEGER NOT NULL DEFAULT 0") end
    -- Starting backups are fixed when a run starts; changing difficulty later doesn't alter them.
    local runCols = {}
    for row in db:nrows("PRAGMA table_info(runs)") do runCols[row.name] = true end
    if not runCols.start_lives then exec("ALTER TABLE runs ADD COLUMN start_lives INTEGER") end
end

function Ledger.setArmedAllowance(allowance)
    return exec(("UPDATE armed SET allowance = %d WHERE id = 1"):format(allowance or 0))
end
Ledger._ensureArmedColumns = ensureArmedColumns

function Ledger.setArmed(runId, difficulty, bought, level)
    return exec(("INSERT OR REPLACE INTO armed (id, run_id, difficulty, bought, level, ts) VALUES (1, %d, %d, %d, %d, %d)")
        :format(runId, difficulty, bought, level, os.time()))
end

-- Refreshed every couple of seconds while primed, so a leftover row can be checked for staleness.
function Ledger.touchArmed()
    return exec(("UPDATE armed SET ts = %d WHERE id = 1"):format(os.time()))
end

-- CET shut down cleanly while primed (a mods reload or the game closing): 1, or 0 to clear.
function Ledger.setArmedClosed(closed)
    return exec(("UPDATE armed SET closed = %d, ts = %d WHERE id = 1"):format(closed, os.time()))
end

function Ledger.getPref(key, default)
    for row in db:nrows(("SELECT value FROM prefs WHERE key = '%s'"):format(key)) do
        return row.value
    end
    return default
end

function Ledger.setPref(key, value)
    return exec(("INSERT OR REPLACE INTO prefs (key, value) VALUES ('%s', %d)"):format(key, value))
end

function Ledger.clearPrefs(prefix)
    return exec(("DELETE FROM prefs WHERE key LIKE '%s%%'"):format(prefix))
end

-- Why the backup is primed, kept with the armed row so a killed game can be judged.
function Ledger.setArmedReason(combat, stars)
    return exec(("UPDATE armed SET combat = %d, stars = %d WHERE id = 1"):format(combat and 1 or 0, stars or 0))
end

function Ledger.setWantedExit(runId, stars, difficulty, bought, level)
    return exec(("INSERT OR REPLACE INTO wanted_exit (run_id, stars, difficulty, bought, level, ts) VALUES (%d, %d, %d, %d, %d, %d)")
        :format(runId, stars, difficulty, bought, level, os.time()))
end

function Ledger.getWantedExit(runId)
    for row in db:nrows(("SELECT * FROM wanted_exit WHERE run_id = %d"):format(runId)) do
        return row
    end
    return nil
end

function Ledger.clearWantedExit(runId)
    return exec(("DELETE FROM wanted_exit WHERE run_id = %d"):format(runId))
end

function Ledger.clearArmed()
    return exec("DELETE FROM armed")
end

function Ledger.getArmed()
    for row in db:nrows("SELECT * FROM armed WHERE id = 1") do
        return row
    end
    return nil
end

function Ledger.countKind(runId, kind)
    if not KINDS[kind] then return 0 end
    for row in db:nrows(("SELECT COUNT(*) AS n FROM events WHERE run_id = %d AND kind = '%s'"):format(runId, kind)) do
        return row.n
    end
    return 0
end

function Ledger.getRun(runId)
    for row in db:nrows(("SELECT * FROM runs WHERE run_id = %d"):format(runId)) do
        return row
    end
    return nil
end

local function lastHash(runId)
    for row in db:nrows(("SELECT hash FROM events WHERE run_id = %d ORDER BY id DESC LIMIT 1"):format(runId)) do
        return row.hash
    end
    return "genesis"
end

function Ledger.addEvent(runId, kind, level)
    if not KINDS[kind] then
        spdlog.error("[IronmanLite] Unknown event kind: " .. tostring(kind))
        return false
    end
    level = math.floor(level or 0)
    local ts = os.time()
    local prev = lastHash(runId)
    local hash, sigtype = sign(prev, runId, ts, kind, level)
    return exec(("INSERT INTO events (run_id, ts, kind, level, prev, hash, sigtype) VALUES (%d, %d, '%s', %d, '%s', '%s', '%s')")
        :format(runId, ts, kind, level, prev, hash, sigtype))
end

function Ledger.createRun(runId, isTest, difficulty, level, startLives)
    local ok = exec(("INSERT INTO runs (run_id, created, status, is_test, difficulty, start_level, start_lives) VALUES (%d, %d, 'active', %d, %d, %d, %d)")
        :format(runId, os.time(), isTest and 1 or 0, difficulty, level, startLives))
    if ok then
        Ledger.addEvent(runId, "start", level)
    end
    return ok
end

local STATUSES = { active = true, flatlined = true, forfeit = true, unverified = true, survived = true }

function Ledger.setStatus(runId, status)
    if not STATUSES[status] then return false end
    return exec(("UPDATE runs SET status = '%s' WHERE run_id = %d"):format(status, runId))
end

-- Net deaths: recorded deaths minus test-build restores.
function Ledger.countDeaths(runId)
    local deaths, restores = 0, 0
    for row in db:nrows(("SELECT kind, COUNT(*) AS n FROM events WHERE run_id = %d AND kind IN ('death', 'restore') GROUP BY kind"):format(runId)) do
        if row.kind == "death" then deaths = row.n else restores = row.n end
    end
    return math.max(0, deaths - restores), deaths
end

-- Recomputes the chain. Any edited, removed or reordered event breaks it.
-- Native-signed events can only be checked while the plugin is loaded; without it they're skipped.
function Ledger.verify(runId)
    local prev = "genesis"
    local count = 0
    for row in db:nrows(("SELECT * FROM events WHERE run_id = %d ORDER BY id ASC"):format(runId)) do
        count = count + 1
        local ok = checkSig(row, prev)
        if row.prev ~= prev or ok == false then
            spdlog.error(("[IronmanLite] Ledger chain broken for run %d at event %d"):format(runId, row.id))
            return false
        end
        prev = row.hash
    end
    -- A run with no events at all has had its history deleted.
    return count > 0
end

return Ledger
