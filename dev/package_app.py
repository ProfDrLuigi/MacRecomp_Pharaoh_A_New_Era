#!/usr/bin/env python3
"""Package the hash-pinned local Pharaoh build as a relocatable ARM64 app."""

import argparse
import bz2
import hashlib
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import struct
import tempfile
from types import SimpleNamespace

PORT = Path(__file__).resolve().parent
REPO = PORT.parents[1]
DEPS = Path(os.environ.get("PCNATIVE_DEPS_ROOT", "/Volumes/Swap/Recomp-Stuff/PCNative"))
PROFILE = json.loads((PORT / "inputs.json").read_text())
APP_NAME = "Pharaoh A New Era"
APP_VERSION = "1.0.1"
WRAPPER_VERSION = "1.0.2"
APP_ID = "org.pcnative.pharaoh-a-new-era"
DEPLOYMENT_TARGET = PROFILE["deployment_target"]
STEAM_LIBRARY = "Pharaoh_Data/Plugins/x86_64/steam_api64.dll"
DXMT_LIBRARIES = ("PCNativeDXMT.dylib", "PCNativeDXMTSystem.dylib", "PCNativeDXMTWindow.dylib")
PROFILE_CONFIG = Path("users/wintomac/AppData/LocalLow/Triskell Interactive/Pharaoh/LocalProfile/pharaoh_config.json")
# Canonical digest of the fresh game's generated settings. The three
# display fields are normalized because diagnostics also exercise launch sizes.
DEFAULT_CONFIG_SHA256 = "e9176d98d257521c10f8eef04eb8bdd128f956bf76ad42e9ef191228974cb77c"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def verify_game(game):
    for name, expected in PROFILE["images"].items():
        if digest(game / name) != expected:
            raise ValueError(f"Unrecognized game or renderer image: {name}")
    if digest(game / STEAM_LIBRARY) != PROFILE["original_steam_library_sha256"]:
        raise ValueError("Unexpected original Steamworks library")
    for name, original in PROFILE["managed_and_metadata"].items():
        expected = PROFILE.get("native_assembly_sha256", original) if name.endswith("/Assembly-CSharp.dll") else original
        if digest(game / name) != expected:
            raise ValueError(f"Unrecognized managed data: {name}")
    data = game / "Pharaoh_Data"
    for path in (data / "globalgamemanagers", data / "Managed/Assembly-CSharp.dll",
                 game / "MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll"):
        if not path.is_file():
            raise ValueError(f"Incomplete local game data: {path}")
    if any(path.is_symlink() for path in game.rglob("*")):
        raise ValueError("The staged game data must be self-contained")


def default_configuration(build):
    source = build / "StateLocal" / PROFILE_CONFIG
    config = json.loads(source.read_text())
    config["Graphics"].update(Width=1920, Height=1080, FullScreenMode=1)
    canonical = json.dumps(config, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()
    if hashlib.sha256(canonical).hexdigest() != DEFAULT_CONFIG_SHA256:
        raise ValueError(f"Expected clean, game-generated default settings in {source}")
    return json.dumps(config, indent=4, ensure_ascii=False) + "\n"


def require_arm64(path):
    architectures = subprocess.check_output(["/usr/bin/lipo", "-archs", path], text=True).split()
    if "arm64" not in architectures:
        raise ValueError(f"Missing ARM64 architecture: {path}")


def create_wrapper_resources(resources, source, game, patched_assembly=None, bootstrap=None):
    aliases = {
        "mono-2.0-bdwgc.dll": "MonoBleedingEdge/EmbedRuntime/mono-2.0-bdwgc.dll",
        "MonoPosixHelper.dll": "MonoBleedingEdge/EmbedRuntime/MonoPosixHelper.dll",
        **{name: f"Pharaoh_Data/Plugins/x86_64/{name}" for name in
           ("Galaxy64.dll", "GalaxyCSharpGlue.dll", "lib_burst_generated.dll")},
    }
    assembly = "Pharaoh_Data/Managed/Assembly-CSharp.dll"
    pins = dict(PROFILE["managed_and_metadata"])
    pins[STEAM_LIBRARY] = PROFILE["original_steam_library_sha256"]
    pins.update({name: PROFILE["images"][name] for name in ("Pharaoh.exe", "UnityPlayer.dll")})
    pins.update({target: PROFILE["images"][name] for name, target in aliases.items()})
    paths = [game / name for name in ("Pharaoh.exe", "UnityPlayer.dll", "Version.json")]
    for directory in ("Pharaoh_Data", "MonoBleedingEdge"):
        paths.extend(path for path in (game / directory).rglob("*") if path.is_file())
    files = []
    for staged in sorted(paths):
        relative = staged.relative_to(game).as_posix()
        original = source / relative
        expected = pins.get(relative) or digest(staged)
        if digest(original) != expected:
            raise ValueError(f"Original Steam file does not match: {relative}")
        files.append(dict(path=relative, size=original.stat().st_size, sha256=expected,
                          critical=relative in pins))
    original_assembly = source / assembly
    patched_assembly = patched_assembly or game / assembly
    old, new = original_assembly.read_bytes(), patched_assembly.read_bytes()
    count = min(len(old), len(new))
    control = bz2.compress(struct.pack("<qqq", count, len(new) - count, 0))
    delta = bz2.compress(bytes((new[i] - old[i]) & 255 for i in range(count)))
    extra = bz2.compress(new[count:])
    patch = resources / "PharaohManaged.bsdiff"
    patch.write_bytes(b"BSDIFF40" + struct.pack("<qqq", len(control), len(delta), len(new))
                      + control + delta + extra)
    with tempfile.TemporaryDirectory() as temp:
        check = Path(temp) / "Assembly-CSharp.dll"
        subprocess.run(["/usr/bin/bspatch", original_assembly, check, patch], check=True)
        if digest(check) != digest(patched_assembly):
            raise ValueError("Invalid managed compatibility patch")
    manifest = dict(files=files, aliases=aliases,
                    directories=["Campaign", "Campaign Sandbox", "Custom Maps"],
                    patched=dict(path=assembly, size=len(new), sha256=digest(patched_assembly), critical=True))
    if bootstrap:
        shutil.copy2(bootstrap, resources / bootstrap.name)
        manifest["bootstrap"] = dict(path=f"Pharaoh_Data/Managed/{bootstrap.name}",
                                     size=bootstrap.stat().st_size, sha256=digest(bootstrap), critical=True)
    (resources / "PharaohImport.json").write_text(json.dumps(manifest, indent=2) + "\n")
    renderer = resources / "Renderer"
    renderer.mkdir()
    for name in ("d3d11.dll", "dxgi.dll", "winemetal.dll"):
        shutil.copy2(game / name, renderer / name)


def package(build, output, deps, wrapper_source=None, patched_assembly=None, bootstrap=None, native_host=None):
    if output.exists():
        raise FileExistsError(output)
    game = build / "GameData"
    verify_game(game)
    defaults = default_configuration(build)
    host = native_host or build / "pharaoh-arm64"
    require_arm64(host)
    framework_sources = build / "Frameworks"
    for name in DXMT_LIBRARIES:
        require_arm64(framework_sources / name)

    shared = runpy.run_path(str(REPO / "tools/package_app.py"))
    run = shared["run"]
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".pharaoh-build-", dir=output.parent) as temp:
        app = Path(temp) / output.name
        contents = app / "Contents"
        macos = contents / "MacOS"
        resources = contents / "Resources"
        frameworks = contents / "Frameworks"
        for directory in (macos, resources, frameworks):
            directory.mkdir(parents=True)

        binary = macos / "pharaoh-arm64"
        launcher = macos / "PharaohLauncher"
        shutil.copy2(host, binary)
        # The relocated diagnostic host resolves its runtime through
        # @executable_path/Frameworks. Keep that path available while the
        # shared packager copies the tested libraries into Contents/Frameworks.
        bootstrap_frameworks = macos / "Frameworks"
        bootstrap_frameworks.symlink_to(framework_sources, target_is_directory=True)
        try:
            libraries = shared["bundle_dylibs"](
                str(binary), str(frameworks),
                [str(framework_sources / name) for name in DXMT_LIBRARIES],
                search_paths=(framework_sources, deps / "native-deps/install/lib",
                              deps / "wintomac/third_party/vkd3d/install/lib",
                              deps / "wintomac/third_party/spirv-cross/install/lib"),
            )
        finally:
            bootstrap_frameworks.unlink()
        run(["/usr/bin/clang", "-arch", "arm64", f"-mmacosx-version-min={DEPLOYMENT_TARGET}",
             "-O2", "-fobjc-arc", str(PORT / "launcher.m"),
             *(["-DPHARAOH_WRAPPER=1", str(PORT / "importer.m"), str(PORT / "localization.m"), "-framework", "QuartzCore"] if wrapper_source else []),
             "-framework", "AppKit",
             "-framework", "CoreGraphics", "-o", str(launcher)])

        if wrapper_source:
            create_wrapper_resources(resources, wrapper_source, game, patched_assembly, bootstrap)
        else:
            payload = resources / "GameData"
            shutil.copytree(game, payload, ignore=shutil.ignore_patterns(
                ".DS_Store", "Player.log", "wintomac_misses.txt", "wintomac_jit.txt", "frames.tsv", "tmp"))
            verify_game(payload)
        (resources / "PharaohDefaultConfig.json").write_text(defaults)
        icon = resources / "AppIcon.icns"
        icon_result = shared["install_icon"](
            SimpleNamespace(icon=str(build / "installer/Pharaoh_0.ico")),
            str(game / "Pharaoh.exe"), str(icon), temp,
        )
        notices = resources / "Licenses"
        notices.mkdir()
        for source in (REPO / "LICENSE", REPO / "THIRD_PARTY_NOTICES.md", REPO / "licenses/LGPL-2.1.txt"):
            shutil.copyfile(source, notices / source.name)

        binaries = [binary, launcher, *(frameworks / name for name in libraries)]
        for executable in binaries:
            require_arm64(executable)
        target = shared["min_macos"]([str(executable) for executable in binaries])
        if target != DEPLOYMENT_TARGET:
            raise ValueError(f"Unexpected minimum macOS version {target}")

        info = {
            "CFBundleName": APP_NAME,
            "CFBundleDisplayName": APP_NAME + (" Wrapper" if wrapper_source else ""),
            "CFBundleIdentifier": APP_ID,
            "CFBundleExecutable": launcher.name,
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": WRAPPER_VERSION if wrapper_source else APP_VERSION,
            "CFBundleShortVersionString": WRAPPER_VERSION if wrapper_source else APP_VERSION,
            "PCNativeGameVersion": PROFILE["game_version"],
            "PCNativeDirectMetal": True,
            "LSMinimumSystemVersion": DEPLOYMENT_TARGET,
            "LSApplicationCategoryType": "public.app-category.games",
            "NSHighResolutionCapable": True,
        }
        if icon_result:
            info["CFBundleIconFile"] = icon.name
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))

        entitlements = Path(temp) / "jit.plist"
        entitlements.write_bytes(plistlib.dumps({"com.apple.security.cs.allow-jit": True}))
        for executable in binaries:
            command = ["/usr/bin/codesign", "--force", "--sign", "-"]
            if executable == binary:
                command.extend(["--entitlements", str(entitlements)])
            run([*command, str(executable)])
        run(["/usr/bin/codesign", "--force", "--sign", "-", str(app)])
        run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)])
        app.rename(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--deps", type=Path, default=DEPS)
    parser.add_argument("--wrapper-source", type=Path, help="Original local Steam installation used to generate the import manifest")
    parser.add_argument("--patched-assembly", type=Path, help="Wrapper-specific managed assembly")
    parser.add_argument("--bootstrap", type=Path, help="Managed mod bootstrap for the wrapper")
    parser.add_argument("--native-host", type=Path, help="Explicit verified ARM64 host build")
    args = parser.parse_args()
    if bool(args.patched_assembly) != bool(args.bootstrap) or (args.bootstrap and not args.wrapper_source):
        parser.error("The wrapper assembly and bootstrap must be supplied together with --wrapper-source")
    package(args.build.resolve(strict=True), args.output.resolve(), args.deps.resolve(strict=True),
            args.wrapper_source, args.patched_assembly, args.bootstrap, args.native_host)
    print(args.output)


if __name__ == "__main__":
    main()
