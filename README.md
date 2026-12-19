# Pharaoh: A New Era — MacRecomp

An Apple Silicon wrapper for the Windows Steam edition of Pharaoh: A New Era, built with PCNative and a native Metal graphics backend.

- **Supported game build** — 1.5 (2023-11-21a), Unity 2019.4.38f1.
- **Wrapper version** — 1.0.2.
- **Requirements** — Apple Silicon, macOS 26.6 or later, and a legally obtained Steam installation of the supported build. Allow approximately 6 GB of free storage for the local import.

## Download and installation

1. Download the wrapper ZIP from [Releases](https://github.com/ProfDrLuigi/MacRecomp_Pharaoh_A_New_Era/releases/latest), extract it and open `Pharaoh A New Era Wrapper.app`.
2. Open **Game files** and select **Import game files…**. Choose your original game installation directory, typically `Steam/steamapps/common/Pharaoh A New Era`. It must contain `Pharaoh.exe`, `UnityPlayer.dll`, `Pharaoh_Data` and `MonoBleedingEdge`.
3. Wait for the import to finish. The wrapper verifies the contents against the supported build, copies the required files to your local profile and applies the compatibility patch there.
4. Open **Game**, choose the resolution, display mode and optional MetalFX scaling, then select **Play**.

The original installation remains intact. After import, the game runs locally in its offline profile. No Windows compatibility application or running Steam client is required. Steam-dependent online features are unavailable.

## Features

- ARM64 recompiled game host with Direct3D 11-to-Metal rendering.
- The redesigned launcher uses the macOS preferred language automatically. English, German, French, Italian and Spanish cover all five languages in the supported game build. Other system languages use English. The game language is managed independently in the game.
- Fullscreen and windowed presentation, including Retina and custom display sizes exposed by the system.
- Optional MetalFX spatial upscaling at 1.5× or 2× and a Metal HUD toggle.
- Persistent shader cache, corrected mouse coordinates and an additional 50 FPS limit in the original graphics settings.
- Local saves, configuration and faster native shutdown with mods disabled.
- Optional experimental BepInEx 5 managed mod loader, with local import and folder management.

## Screenshots

![Pharaoh main menu with the Metal HUD](screenshots/main-menu.png)

![Native macOS launcher with display and MetalFX settings](screenshots/launcher.png)

![BepInEx mod management](screenshots/launcher-mods.png)

![Game files and import controls](screenshots/launcher-files.png)

![Gameplay in Nubt with MetalFX spatial upscaling](screenshots/gameplay-metalfx.png)

## Mods and custom maps

The **Mods** page includes **Import Mods…**, **Open Mods Folder** and an **Enable BepInEx mods (experimental)** switch. Select the root directory of an existing BepInEx 5 installation containing `BepInEx/core`, `BepInEx/plugins` and any optional `ModResources` or mod configuration files. The wrapper creates its writable mod directories automatically on first launch at `~/Library/Application Support/PCNative/Pharaoh A New Era/Mods`, including `BepInEx/core`, `BepInEx/plugins`, `BepInEx/config` and `ModResources`. Imported mods are stored there. Existing files are retained during subsequent imports. Update or remove individual plugins in Finder while the game is closed.

Managed plugins run through the Unity Mono runtime. Compatibility depends on the plugin and its dependencies, especially when it patches methods at runtime using Harmony or MonoMod. Keep mods disabled for a clean launch or to troubleshoot a plugin. If a mod causes startup trouble, uncheck the mod option in the launcher.

The existing PANE mod pack was tested with this wrapper. BepInEx discovered 43 plugin entries, reported numerous applied patches, and the game rendered its menu. Individual gameplay effects remain unverified. The supplied custom-font configuration reported an empty filename, and the mod-enabled test hung during shutdown. BepInEx support remains experimental.

Custom campaign and map files can be placed in the corresponding `Campaign`, `Campaign Sandbox` and `Custom Maps` directories under the imported `GameData` folder.

## Local files

The wrapper uses the following directory for imported game data, saves, mods and caches.

```text
~/Library/Application Support/PCNative/Pharaoh A New Era/
```

The `Launcher.plist` file stores graphics and mod preferences. `ShaderCache` holds persistent graphics conversion data. `Player.log` contains the last interactive game's output; BepInEx writes its own log under `Mods/BepInEx` when disk logging is enabled.

The intro video is skipped because the native host does not implement Windows Media Foundation. Other video playback and all later campaign stages have not been comprehensively tested.

## Development

The `dev/` directory contains the game-specific source and packaging scripts. The scripts are mirrored from `ports/pharaoh-a-new-era` in the PCNative source tree. Build them in that tree, where the shared runtime and tooling are available. For a PCNative revision without the Mono AOT loader fix, the corresponding source patch is included as `dev/mono-aot-loader.patch`. The build uses the [PCNative](https://github.com/ProfDrLuigi/PCNative) runtime, a locally staged exact game version and the pinned dependencies described in `dev/README.md` and `dev/inputs.json`.

Original game files, personal saves, installed mods and compiled game binaries are excluded from this source repository. The local wrapper requires a matching original installation on first launch.

Pharaoh: A New Era belongs to its respective rights holders. This project is an unofficial compatibility effort.
