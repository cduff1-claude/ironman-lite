# Ironman Lite

Ironman Lite is a lives-based hardcore mode for Cyberpunk 2077 (2.51+). V's relic can back up their engram a limited
number of times. Deaths are recorded outside the save, so reloading doesn't bring a life back.

- `cet/RelicBackup/`: the Cyber Engine Tweaks mod (game logic, ledger, settings page)
- `plugin/`: the RED4ext native plugin (ledger signing, crash and freeze detection)
- `.github/workflows/build.yml`: builds the plugin on GitHub's Windows runners

The signing key is read from the `RB_KEY` repository secret at build time and never committed.
