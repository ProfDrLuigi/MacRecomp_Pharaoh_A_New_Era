#!/usr/bin/env python3
"""Compile the managed Unity mod entry point and inject it into the pinned native assembly."""
import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from local_profile import CECIL_RELATIVE, CECIL_SHA256, digest, sdk_paths


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("--deps", type=Path, default=Path("/Volumes/Swap/Recomp-Stuff/PCNative"))
    args = parser.parse_args()
    port = Path(__file__).resolve().parent
    managed = args.build / "GameData/Pharaoh_Data/Managed"
    output = args.build / "PharaohModBootstrap.dll"
    patched = args.build / "Assembly-CSharp.wrapper.dll"
    cecil = args.deps / CECIL_RELATIVE
    if digest(cecil) != CECIL_SHA256:
        raise ValueError("Unexpected Mono.Cecil")
    dotnet = shutil.which("dotnet")
    compiler, refs, framework, runtime = sdk_paths(dotnet, None)
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        subprocess.run([dotnet, str(compiler), "-nologo", "-target:library", "-nostdlib+",
                        "-optimize+", f"-out:{output}",
                        *[f"-reference:{managed / name}" for name in
                          ("mscorlib.dll", "System.dll", "UnityEngine.CoreModule.dll")],
                        str(port / "mod_bootstrap.cs")], check=True)
        tool = work / "Inject.dll"
        shutil.copy2(cecil, work / "Mono.Cecil.dll")
        subprocess.run([dotnet, str(compiler), "-nologo", "-target:exe", "-nostdlib+",
                        f"-out:{tool}", f"-reference:{cecil}",
                        *[f"-reference:{path}" for path in sorted(refs.glob("*.dll"))],
                        str(port / "inject_mod_bootstrap.cs")], check=True)
        tool.with_suffix(".runtimeconfig.json").write_text(json.dumps({"runtimeOptions": {
            "tfm": framework, "framework": {"name": "Microsoft.NETCore.App", "version": runtime}}}))
        subprocess.run([dotnet, str(tool), str(managed / "Assembly-CSharp.dll"), str(output), str(patched)], check=True)
    print(output, patched)


if __name__ == "__main__":
    main()
