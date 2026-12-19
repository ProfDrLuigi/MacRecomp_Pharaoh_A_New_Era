# Pharaoh: A New Era

The pinned Windows installation identifies itself as
`2023_11_21a_patch1.5_steam` (commit 4733e94), using Unity 2019.4.38f1
(fdbb7325fa47) and Mono. `inputs.json` records the image hashes and app ID
1351080. The host targets ARM64 and macOS 26.6.

## Native translation

Set `SOURCE` to the installed game directory, `DXMT` to the verified DXMT
distribution, and use the local PCNative Python environment with iced-x86.
The DXMT version matches `ports/farthest-frontier/inputs-dxmt.sha256`.

```sh
export PCNATIVE_DEPS_ROOT=/Volumes/Swap/Recomp-Stuff/PCNative
BUILD="$PCNATIVE_DEPS_ROOT/builds/pharaoh-a-new-era"
PY="$PCNATIVE_DEPS_ROOT/python/bin/python"
"$PY" -B -m recomp "$SOURCE/Pharaoh.exe" "$SOURCE/UnityPlayer.dll" \
  "$SOURCE/MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll" \
  "$SOURCE/MonoBleedingEdge/EmbedRuntime/MonoPosixHelper.dll" \
  "$SOURCE/Pharaoh_Data/Plugins/x86_64/lib_burst_generated.dll" \
  "$SOURCE/Pharaoh_Data/Plugins/x86_64/Galaxy64.dll" \
  "$SOURCE/Pharaoh_Data/Plugins/x86_64/GalaxyCSharpGlue.dll" \
  "$DXMT/x86_64-windows/dxgi.dll" "$DXMT/x86_64-windows/d3d11.dll" \
  "$DXMT/x86_64-windows/winemetal.dll" \
  --dll-base dxgi.dll=0x10010000000 --dll-base d3d11.dll=0x4ee40000000 \
  --dll-base winemetal.dll=0x10040000000 \
  --synthesize-dll-relocs lib_burst_generated.dll -o "$BUILD/game.gen" -j 10
export MACOSX_DEPLOYMENT_TARGET=26.6 WINTOMAC_JOBS=12
export WINTOMAC_O0_UNITS='recomp_mono_2_0_bdwgc_0018.c recomp_mono_2_0_bdwgc_0029.c'
printf 'CFLAGS += -fno-global-isel\nLDFLAGS += --ld-path=/opt/homebrew/bin/ld64.lld\n' |
  make -f Makefile -f - PCNATIVE_STATIC_ONLY=0 link \
  GEN="$BUILD/game.gen" OUT="$BUILD/pharaoh-base-arm64"
"$PY" -B ports/pharaoh-a-new-era/build_host.py --deps "$PCNATIVE_DEPS_ROOT" \
  "$BUILD/game.gen" "$BUILD/pharaoh-arm64"
```

The two named large Mono units use the repository's per-unit O0 override.
The host validates the exact PE inputs and Mono's assigned guest address.
The original Boehm collector scans guest and native roots, including
suspended-thread context. The translated Mono interpreter handles dynamically
generated control code and its validated context-restoration trampoline.
DXMT provides the native Metal device.

Stage the original resources and runtime binaries under `GameData`, with
original PE modules also discoverable in its top-level DLL path. Use the
original Steam API image recorded in `inputs.json` for Unity plug-in
discovery. The offline provider returns the original unavailable-client
result and the diagnostic denies network connections.

Build and stage the same three native DXMT dylibs as the existing
Farthest Frontier Metal variant under `Frameworks`. The host relocates its
other native library dependencies there.

## Managed compatibility and launcher

The game catches an unavailable Steam client but subsequently uses the Steam
ID unconditionally as a directory component for local files. The managed
compatibility tool checks the original Unity Mono assemblies and rewrites
13 local filesystem conversions to use `LocalProfile` when the real Steam
client is unavailable. It preserves the original Steam state, Steam ID
lookup for authenticated sessions, and achievement logic. The native host
also lacks Windows Media Foundation. Its launcher sets
`PCNATIVE_INTRO_UNAVAILABLE=1`, enabling the original intro completion
callback after the menu panel reaches its normal Shown state. The original
video path remains available when this flag is absent. All other original
managed methods are checked for unchanged normalized IL. Graphics options
include 50 FPS alongside the original values and now retain every display
mode reported by Unity, including the narrower Retina display ratios.

```sh
"$PY" -B ports/pharaoh-a-new-era/local_profile.py "$SOURCE" "$BUILD/Assembly-CSharp.native-options.dll"
cp "$BUILD/Assembly-CSharp.native-options.dll" "$BUILD/GameData/Pharaoh_Data/Managed/Assembly-CSharp.dll"
ports/pharaoh-a-new-era/run_diagnostic.sh "$BUILD" "$BUILD/StateLocal"
"$PY" -B ports/pharaoh-a-new-era/package_app.py "$BUILD" '/Volumes/Swap/Pharaoh A New Era.app'
```

The app bundle is version 1.0.1 and shows the original version 1.5
(2023-11-21a) separately. The German or English AppKit launcher writes the
selected display size and mode to the actual game's local configuration.
The same deduplicated list of CoreGraphics logical and pixel modes, plus
common virtual render resolutions through 3840 × 2160, is passed to Win32
mode enumeration and the original Unity graphics menu. MetalFX spatial
upscaling is optional (off, 1.5× or 2×); the launcher labels the render
resolution separately from the computed output resolution. The shader
conversion database stays in the user shader cache. The renderer uses the
system Metal cache, avoiding the failed private path selection.
The bundled default configuration is derived from the clean game-created
profile in StateLocal, with graphics dimensions normalized to the original
defaults. Subsequent launches preserve the other game preferences. Saves,
settings and shader cache live under `~/Library/Application Support/PCNative/Pharaoh A New Era`.
The runtime does not open Steam or require a network connection. The
package includes only locally supplied game resources and pinned native
libraries, and is signed locally.

## Runtime verification

The lift translated 160,718 functions from 10 images. The ARM64 host
initialized Unity and DXMT in a muted test with the Metal HUD enabled on
macOS 27.3 and M4 Max. It rendered the animated loading screen, the original
title scene and game modes, and entered the first campaign in Nubt
("A Village Is Born"). The HUD showed 60 FPS in the game and menus at
1280 × 720. Loading the first campaign took substantially longer than
rendering individual gameplay frames. Steam initialization returned false
and the game created the local profile. No Steam client was running during
this test. The native media fallback is limited to the intro movie, and
other video playback has not been validated. Audio playback and later
campaign stages have not been tested. The native Win32 message queue now
provides screen-space mouse positions to Unity before it converts them to
client coordinates, and physical mouse motion supersedes diagnostic pointer
state. The SDL regression checks cover window scaling, a negative origin,
raw events and pointer handover. The updated package successfully launched
Nubt and displayed the new 50 FPS setting, which persisted in the local
configuration and rendered 50 FPS in the HUD.

The final package was tested with MetalFX 2×, 1920 × 1080 scene rendering
and 3840 × 2160 spatially scaled output confirmed in the Metal HUD. The
Nubt gameplay scene showed approximately 87 FPS with that configuration
and the in-game frame limit disabled during the test. The
separate O3 experiment for the Mono interpreter and transformation units
reached the graphics menu. Its measured menu frame rates varied with the
scene and provided no reproducible gain, so the final host retains the
validated O2 translation.

## Shutdown verification (1.0.1)

The original shutdown reached `mono_jit_cleanup` / `mono_thread_manage`
then indefinitely waited for one already-exited guest thread. Native
stack sampling and the Mono wait array confirmed the stale registration.
The pinned Mono DllMain handles DLL_THREAD_DETACH by calling its own thread
info detach routine. Pharaoh now delivers that notification on each exiting
registered guest thread before signaling its Win32 thread handle. The
original engine cleanup also reads the process error mode, now supported
by GetErrorMode and SetErrorMode. In a muted ARM64 test on macOS 27.3
with Metal HUD, the normal macOS quit request completed in 0.79 seconds
and Unity reached TerminateProcess(0) with host exit code 0.

## Import wrapper and BepInEx

The import wrapper omits the original installation from the app resources. Its
manifest records the verified Steam build's complete required file catalogue.
The launcher copies and hashes each imported file, applies a BSDIFF40 patch to
Assembly-CSharp.dll, verifies the patched hash, and installs the completed tree
under the local Application Support profile. The previous imported game data is
preserved until a replacement has been fully prepared. The native renderer and
bootstrap are app resources. The launcher retains the existing portable profile,
MetalFX, display options and shader cache.

Build the optional mod-capable wrapper after staging the regular native build.
The mod host includes the fix for Mono's probes for in-memory AOT sidecars
(`data-<hex>.dll`), which must return ERROR_MOD_NOT_FOUND when no translated
native module exists. `build_mod_bootstrap.py` compiles the managed bootstrap
against the exact Unity assemblies and inserts the startup call into the
verified native assembly's CoreSceneManager.Awake. The launcher automatically creates the local Mods directory and its BepInEx core, plugins, config and ModResources directories. The mod loader starts only
when explicitly enabled in the launcher. It loads a user-supplied BepInEx 5
installation from the writable local Mods directory and uses the managed
chainloader; Doorstop and Windows native injection DLLs are unnecessary.

```sh
"$PY" -B ports/pharaoh-a-new-era/build_host.py "$BUILD/game.gen" "$BUILD/pharaoh-mod-host-arm64" --deps "$PCNATIVE_DEPS_ROOT"
"$PY" -B ports/pharaoh-a-new-era/build_mod_bootstrap.py "$BUILD"
"$PY" -B ports/pharaoh-a-new-era/package_app.py "$BUILD" '/path/to/Pharaoh A New Era Wrapper.app' \
  --wrapper-source "$SOURCE" --native-host "$BUILD/pharaoh-mod-host-arm64" \
  --patched-assembly "$BUILD/Assembly-CSharp.wrapper.dll" --bootstrap "$BUILD/PharaohModBootstrap.dll"
```

The wrapper CLI supports import without launching and explicit mod selection
for testing. The state directory can point to an isolated profile.

```sh
LAUNCHER='/path/to/Pharaoh A New Era Wrapper.app/Contents/MacOS/PharaohLauncher'
"$LAUNCHER" --import "$SOURCE" --import-only --state "$BUILD/StateWrapperTest"
"$LAUNCHER" --import-mods "$SOURCE" --import-only --state "$BUILD/StateWrapperTest"
MTL_HUD_ENABLED=1 "$LAUNCHER" --play --mods --mute --windowed --resolution 1280x720 --diagnostics --state "$BUILD/StateWrapperTest"
```

Use `--no-mods` for the unmodified gameplay path. The import operation keeps
existing mod configuration files during repeated imports. Compatibility of
individual plugins and native detours requires testing in the actual game.

Wrapper verification on macOS 27.3 / M4 Max used the original Steam installation.
The wrapper successfully imported and verified 208 files, rejected an incomplete
source folder with a readable error, and preserved the local game and mod state.
With BepInEx enabled, the existing PANE mod pack discovered 43 plugin entries.
The logs showed plugin startup and numerous successful patch reports, and the
game rendered its menu after the chainloader ran. Individual gameplay effects
were not independently tested. The custom-font plugin reported an empty font
filename. The mod-enabled test also encountered a Mono thread-management wait
during normal shutdown, so the mod option is marked experimental.

Wrapper 1.0.2 uses a dedicated dark launcher window with a sidebar and separate
Game, Mods and Game Files pages, matching the layout of the Vancouver 2010
wrapper. The Game Files page opens automatically on first launch and disables
Play until an import is complete. Repeat imports use the same validated and
transactional installation path.

The launcher automatically follows the macOS preferred language. The pinned
game's localization resources contain English, French, Italian, German and
Spanish; those same five languages are supported by the launcher and its
custom import dialogs. Other system languages fall back to English. The game's
language is managed independently by its own configuration and menu. Locale
resolution was checked for all five languages and an unsupported Polish locale.
The new launcher was tested through the Game, Mods and Game Files tabs, and
launched the game successfully in an existing imported profile.
