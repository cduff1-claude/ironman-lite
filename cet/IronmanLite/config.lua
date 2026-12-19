-- Ironman Lite: configuration
-- Stage 1 (core loop). Values marked "placeholder" get tuned later.

return {
    VERSION = "0.2.5-stage2",

    -- Dev build: lets a run start on an existing save and lets lost lives be restored.
    -- Runs started in a dev build are flagged as Test runs in the ledger. Must be false in release.
    DEV = true,

    -- Deaths within this many seconds of a load don't count (death-loop protection).
    DEATH_GRACE_SECONDS = 10,

    -- Seconds to wait after a load before reading the save and showing the lives message,
    -- so the HUD is ready to display it.
    LOAD_MESSAGE_DELAY = 3,

    -- Rage-quit protection. V is "armed" while in combat, and stays armed this many seconds
    -- after combat ends. Leaving the session while armed (loading a save, quitting to menu,
    -- Alt-F4) counts as a death.
    ARM_HOLD_SECONDS = 5,

    -- Stuck-combat release: if the game keeps V "in combat" with nothing happening, V is
    -- released once all of these hold: no health lost for this long, effective health
    -- (health + overshield) at or above this percentage, and healing item charges full.
    STALE_COMBAT_SECONDS = 60,
    STALE_MIN_HEALTH = 95,
    ARM_POLL_SECONDS = 0.25,
    -- On-screen warning when V becomes armed, shown at most once per this many seconds.
    ARM_WARNING_COOLDOWN = 30,

    -- Difficulty presets. Index matters: it's what gets stored in the save.
    PRESETS = {
        -- crashAllowance: exits while armed that the native plugin can't classify
        -- (or every armed exit, if the plugin is missing) that are forgiven per run.
        { key = "easy",   name = "Easy",   lives = 5, crashAllowance = 3 },
        { key = "medium", name = "Medium", lives = 3, crashAllowance = 2 },
        { key = "hard",   name = "Hard",   lives = 1, crashAllowance = 1 },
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
