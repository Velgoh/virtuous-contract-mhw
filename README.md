# Virtuous Contract (MHW:I Modpack)

Drop-in modpack for **Monster Hunter: World** (Iceborne 15.23).

---

## Install

1. Download `VirtuousContract_Core_v1.1.0.zip` from [Releases](https://github.com/Velgoh/virtuous-contract-mhw/releases/latest) (and optionally `VirtuousContract_Audio_Cosmetics_v1.1.0.zip` for the BGM pack and armor skins).
2. Extract the archive and paste its contents directly into your `Monster Hunter World` game folder (where `MonsterHunterWorld.exe` lives), merging folders when prompted.
3. Launch the game normally.

- **Uninstall**: remove `dinput8.dll`, `loader.dll`, `loader-config.json`, `winmm.dll`, `FASMX64.dll`, `Lua/`, `LICENSES/`, and `nativePC/` from your game folder.

---

## Included Mods

### Loaders & Frameworks
- **Stracker's Loader** (`dinput8.dll`, `loader.dll`, `loader-config.json`, `MonsterLoader.dll`, `QuestLoader.dll`)
- **SharpPluginLoader 3.0.0** (`winmm.dll`, `FASMX64.dll`, `nativePC/plugins/CSharp/Loader/`)
- **Performance Booster & Plugin Loader / CRC Bypass** (`!CRCBypass.dll`)
- **LuaEngine** (`LuaEngine.dll`, `LuaEngineAudio.dll`, `LuaEngineUI.dll`, `LICENSES/LuaEngine_LICENSE.txt`)

### Custom / Modified
- **AutoLS World — Long Sword Auto-ISS Only (LEGIT, `v0.2.2-AutoDefenseR17`)** (`Lua/AutoLS_World.lua`, `Lua/AutoLS_Settings.ini`, toggle: `Ctrl+1`)
  - Based on Auto Dodge v0.3.0 LEGIT, scoped to Long Sword Special Sheathe -> Auto-ISS (`Action 99 -> 102`) with fixes for 0-damage roar/tremor contacts, Master Rank effluvium/acid DoT filtering, Velkhana `react=(39,0)` frost-mist & `react=(4,0)` wind/aura false triggers, and 2 MB startup log rotation.
- **HookCollisionFixSPL** (`nativePC/plugins/CSharp/HookCollisionFixSPL/`, source in `src/HookCollisionFixSPL/`)
  - Repairs `LuaEngine.dll` MinHook trampolines vs. SharpPluginLoader's `Monster:Dtor` / `Monster:Ctor` hooks.
- **SimpleQuestCompleteSPL** (`nativePC/plugins/CSharp/SimpleQuestCompleteSPL/`, source in `src/SimpleQuestCompleteSPL/`)
  - Press `Home` to complete the active quest or skip the end-of-quest return timer via SPL lifecycle events (no extra native hooks).

### Long Sword & Combat
- **Wilds Long Sword v2.9.4** (`ws_longSword.dll`, `LongSwordFix.dll`, `CatCar.dll`, `Sharpness.dll`, `nativePC/plugins/config/`, `nativePC/hm/wp/wp03/`, `nativePC/common/text|ui/`)
- **JCE ISS-Enhanced** (`nativePC/Dimcirui/`, `nativePC/wp/swo/epv/hm_wp03.epv3`, 3 `.shlp` overrides in `nativePC/hm/wp/wp03/shell/data/`, `nativePC/sound/wwise/Windows/wp03_swo_epvsp.nbnk`)
- **DPS Tick Fix** (`DPSTickFix.dll`)
- **Unlock Hate Value Cap** (`hate_cap_plugin.dll`, `hate_cap_plugin.cfg`)
- **Palico No Longer Distract Monster** (`nativePC/common/em/em_common_param.ecp`)

### QoL, Layered Armor & Camera
- **MHW AutoLoot v1.2.1** (`nativePC/plugins/CSharp/MhwAutoLoot/`)
- **Better Matchmaking v2.5** (`nativePC/plugins/CSharp/BetterMatchmaking/`)
- **Layered Armor Unlocked and Free** (`nativePC/common/equip/armor.am_dat`, `armor.eq_crt`)
- **Custom FOV 2.0** (`CustomFOV.dll`, `CustomFOV.toml`)
- **SlowMoKillCam (Kill Only)** (`SlowMoKillCam.dll`, `SlowMoKillCam.ini`)
- **Cutscene Skip** (`CutsceneSkip.dll`)
- **FastResultNCS** (`FastResultNCS.dll`)
- **SmithySkip** (`SmithySkip.dll`)

### Audio & Cosmetics (`VirtuousContract_Audio_Cosmetics_v1.1.0.zip`, optional)
- **NieR: Automata / Gestalt-RepliCant & Drakengard Music Pack** (`nativePC/sound/wwise/Windows/*.npck`, `*.nbnk`)
- **Mai S3 Sakura Skin** (`nativePC/pl/f_equip/pl126_0000/`, `nativePC/pl/ST_Tex/`)
- **Wuthering Waves Zani Outfit (Replaces Oolong)** (`nativePC/pl/f_equip/pl127_0000/`, `nativePC/pl/karbon_tex/`, `nativePC/pl/zanitex/`)

---

## Save Backup

`VirtuousContract_SaveBackup_v1.1.0.zip` contains `remote/SAVEDATA1000` and `PhotoData00..02.dat` (from `2026-12-04`). Copy the contents of `remote/` into `Steam\userdata\<SteamID3>\582010\remote\`. Note that MHW saves are bound to SteamID3 `453176860` — use **MHW Save Transfer** if loading onto a different Steam account.

---

## Support

Glory to mankind.
