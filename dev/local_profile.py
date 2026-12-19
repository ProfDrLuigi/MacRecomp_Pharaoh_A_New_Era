#!/usr/bin/env python3
"""Build and run the pinned assembly's private filesystem, video-fallback, and graphics options conversions."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


PORT = Path(__file__).resolve().parent
CECIL_RELATIVE = Path(
    "tools/ilspy/.store/ilspycmd/9.1.0.7988/ilspycmd/9.1.0.7988/"
    "tools/net8.0/any/Mono.Cecil.dll"
)
CECIL_SHA256 = "831dca77470d85cb6ffbea3072daa7a3df5b7c9fcfd9c3f43674a9be99d4bfcf"


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def sdk_paths(dotnet, environment):
    listing = subprocess.check_output(
        [dotnet, "--list-sdks"], env=environment, text=True
    )
    versions = [
        (tuple(int(x) for x in match.group(1).split(".")),
         Path(match.group(2)) / match.group(1))
        for match in re.finditer(r"^(\d+\.\d+\.\d+) \[(.+)\]$", listing, re.M)
    ]
    if not versions:
        raise ValueError("A local .NET SDK is required")
    version, sdk = max(versions)
    root = sdk.parent.parent
    reference_root = root / "packs/Microsoft.NETCore.App.Ref"
    runtimes = [
        (tuple(int(x) for x in path.name.split(".")), path.name)
        for path in reference_root.iterdir()
        if re.fullmatch(r"\d+\.\d+\.\d+", path.name)
        and int(path.name.split(".")[0]) == version[0]
        and (root / "shared/Microsoft.NETCore.App" / path.name).is_dir()
    ]
    if not runtimes:
        raise ValueError("Matching local .NET runtime and reference pack are required")
    _, runtime = max(runtimes)
    framework = f"net{version[0]}.0"
    refs = reference_root / runtime / "ref" / framework
    if not refs.is_dir():
        raise ValueError(f"Missing SDK reference assemblies: {refs}")
    return sdk / "Roslyn/bincore/csc.dll", refs, framework, runtime


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("game_data", type=Path, help="Staged game directory (containing Pharaoh_Data)")
    parser.add_argument("output", type=Path, help="Separate, new Assembly-CSharp output file")
    parser.add_argument("--deps", type=Path, default=os.environ.get(
        "PCNATIVE_DEPS_ROOT", "/Volumes/Swap/Recomp-Stuff/PCNative"))
    parser.add_argument("--cecil", type=Path, help="Optional path to the exact pinned local Mono.Cecil dependency")
    args = parser.parse_args()
    managed = args.game_data.resolve(strict=True) / "Pharaoh_Data/Managed"
    output = args.output.resolve()
    if output.exists():
        raise ValueError(f"Output already exists: {output}")
    if not output.parent.is_dir():
        raise ValueError(f"Missing output directory: {output.parent}")
    cecil = (args.cecil or args.deps / CECIL_RELATIVE).resolve(strict=True)
    if digest(cecil) != CECIL_SHA256:
        raise ValueError(f"Unexpected Mono.Cecil dependency: {cecil}")
    dotnet = shutil.which("dotnet")
    if dotnet is None:
        raise ValueError("A local .NET SDK is required")
    environment = os.environ | {
        "DOTNET_SKIP_FIRST_TIME_EXPERIENCE": "1",
        "DOTNET_CLI_TELEMETRY_OPTOUT": "1",
        "DOTNET_NOLOGO": "1",
    }
    compiler, reference_dir, framework, runtime = sdk_paths(dotnet, environment)
    with tempfile.TemporaryDirectory(prefix="local-profile-tool-", dir=output.parent) as temp:
        work = Path(temp)
        tool = work / "LocalProfile.dll"
        dependency = work / "Mono.Cecil.dll"
        shutil.copy2(cecil, dependency)
        subprocess.run(
            [dotnet, str(compiler), "-nologo", "-target:exe", "-nostdlib+",
             "-langversion:latest", "-nullable:enable",
             f"-out:{tool}", f"-reference:{dependency}",
             *[f"-reference:{path}" for path in sorted(reference_dir.glob("*.dll"))],
             str(PORT / "local_profile.cs")],
            env=environment, check=True,
        )
        tool.with_suffix(".runtimeconfig.json").write_text(json.dumps({
            "runtimeOptions": {
                "tfm": framework,
                "framework": {"name": "Microsoft.NETCore.App", "version": runtime}
            }
        }))
        subprocess.run(
            [dotnet, str(tool), str(managed), str(PORT / "inputs.json"), str(output)],
            env=environment, check=True,
        )


if __name__ == "__main__":
    main()
