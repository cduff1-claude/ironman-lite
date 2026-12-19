-- Ironman Lite: configuration
-- Stage 1 (core loop). Values marked "placeholder" get tuned later.

return {
    VERSION = "0.3.2-stage2",

    -- Dev build: lets a run start on an existing save and lets lost lives be restored.
    -- Runs started in a dev build are flagged as Test runs in the ledger. Must be false in release.
    DEV = true,

    -- Deaths within this many seconds of a load don't count (death-loop protection), and
    -- nothing primes the backup during this time, so leaving again straight away is free.
    DEATH_GRACE_SECONDS = 10,

    -- Seconds to wait after a load before reading the save and showing the lives message,
    -- so the HUD is ready to display it.
    LOAD_MESSAGE_DELAY = 3,

    -- Rage-quit protection. The engram backup is "primed" while V is in combat, and stays
    -- primed this many seconds after combat ends (or until the game saves). Leaving the
    -- session while primed (loading a save, quitting to menu, Alt-F4) costs a backup.
    ARM_HOLD_SECONDS = 0,
    -- How often the primed state's timestamp is refreshed, and how far it may lag the
    -- game's last heartbeat before a leftover primed state is treated as stale (a bug).
    ARM_REFRESH_SECONDS = 2,
    ARM_STALE_SECONDS = 6,
    -- Consecutive failed checks (4 per second) before failing safe and standing down.
    ARM_MAX_CHECK_FAILURES = 4,

    -- Stuck-combat release: if the game keeps V "in combat" with nothing happening, V is
    -- released once all of these hold: no health lost for this long, the regular health bar
    -- full (overshield ignored), and healing item charges full.
    STALE_COMBAT_SECONDS = 60,
    ARM_POLL_SECONDS = 0.25,

    -- Difficulty presets. Index matters: it's what gets stored in the save.
    PRESETS = {
        -- crashAllowance: only used if the native plugin is missing. Without it a crash can't be
        -- told apart from a killed process, so this many exits while armed are forgiven per run.
        -- wantedPrimes: a police wanted level (1+ stars) keeps the backup primed until it's lost.
        { key = "easy",   name = "Easy",   lives = 5, crashAllowance = 3, wantedPrimes = false },
        { key = "medium", name = "Medium", lives = 3, crashAllowance = 2, wantedPrimes = true },
        { key = "hard",   name = "Hard",   lives = 1, crashAllowance = 1, wantedPrimes = true },
    },
    DEFAULT_PRESET = 2,

    -- Quest fact names. Facts are signed 32-bit ints stored in the save by the game itself,
    -- so they survive a save being loaded and re-saved without this mod.
    FACT = {
        run    = "ironmanlite_run_id",
        diff   = "ironmanlite_difficulty",
        bought = "ironmanlite_lives_bought",
        test   = "ironmanlite_test_run",
    },
}
