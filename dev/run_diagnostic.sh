#!/bin/bash
set -euo pipefail

if [[ $# != 2 ]]; then
    echo "Usage: $0 BUILD_DIRECTORY STATE_DIRECTORY" >&2
    exit 2
fi
build="$(cd -- "$1" && pwd -P)"
mkdir -p -- "$2"
state="$(cd -- "$2" && pwd -P)"
game="$build/GameData"
cd -- "$game"

unset WINTOMAC_EXE WINTOMAC_NO_INTERP WINTOMAC_STEAM_API
export WINTOMAC_ROOT="$game" WINTOMAC_DATA_DIR="$state" WINTOMAC_APPNAME="Pharaoh A New Era"
export WINTOMAC_DLLPATH="$game" WINTOMAC_BUNDLED_ONLY=1 WINTOMAC_REGISTRY="$state/user.reg"
export WINTOMAC_JIT=interp-control WINTOMAC_JIT_THRESHOLD=48 MONO_ENV_OPTIONS=--interp MONO_DEBUG=explicit-null-checks
export PCNATIVE_DXMT_HOST="$build/Frameworks/PCNativeDXMT.dylib" DXMT_LOG_PATH="$state" DXMT_SHADER_CACHE_PATH="$state/ShaderCache"
export DXMT_USE_DEFAULT_METAL_CACHE=1
export MTL_HUD_ENABLED=1 SDL_AUDIO_DRIVER=dummy SDL_AUDIODRIVER=dummy WINTOMAC_AUDIO_NULL=1
export SteamAppId=1351080 SteamGameId=1351080
export WINTOMAC_FRAME_LOG="$state/frames.tsv" WINTOMAC_IMAGE_MAP_RETRIES=3
export PCNATIVE_INTRO_UNAVAILABLE=1
export WINTOMAC_DIAGNOSTIC_DIR="$(mktemp -d "$state/diagnostics.XXXXXXXX")"

exec /usr/bin/sandbox-exec -p '(version 1) (allow default) (deny network*)' \
    "$build/pharaoh-arm64" "$game/Pharaoh.exe" -force-d3d11 -screen-fullscreen 0 \
    -screen-width 1280 -screen-height 720 -noaudio -logFile -
