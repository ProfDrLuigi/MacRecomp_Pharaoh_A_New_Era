#!/usr/bin/env python3
"""Link the pinned Pharaoh 1.5 Unity Mono translation to the ARM64 Metal host."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

PORT = Path(__file__).resolve().parent
REPO = PORT.parents[1]
FRONTIER = PORT.parent / "farthest-frontier"
STRONGHOLD = PORT.parent / "stronghold-de"
MONO_BASE = 0x1F480000000
STACK_SIZE = 64 * 1024 * 1024


def verify_inputs(report):
    images = {Path(image["path"]).name: image for image in report["images"]}
    expected = json.loads((PORT / "inputs.json").read_text())["images"]
    if images.keys() != expected.keys():
        raise ValueError("The translation does not contain the pinned image set")
    for name, digest in expected.items():
        with Path(images[name]["path"]).open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != digest:
                raise ValueError(f"Unsupported translation input {name}")
    if int(images["mono-2.0-bdwgc.dll"]["base"], 0) != MONO_BASE:
        raise ValueError("Mono was translated at a different guest address")


def link(generated, output, deps, jobs):
    report = json.loads((generated / "report.json").read_text())
    verify_inputs(report)
    frontier = runpy.run_path(str(FRONTIER / "build_gc_host.py"))
    stronghold = runpy.run_path(str(STRONGHOLD / "build_windows_host.py"))
    replace_once = stronghold["replace_once"]
    profile = frontier["GcProfile"](
        checksums="", push_all=0x313004, push_all_stacks=0x313178,
        suspend_return=0x316AFA, context_returns=(0x316B14,),
        resume_returns=(0x316B22, 0x316556), duplicate_return=0x315425,
    )
    threads = frontier["threads_source"](profile, image_base=MONO_BASE)
    threads = replace_once(threads, "pthread_attr_setstacksize(&at, 8u << 20)",
                           f"pthread_attr_setstacksize(&at, {STACK_SIZE}u)")
    # This pinned Mono's DllMain (RVA 0x1050) handles DLL_THREAD_DETACH
    # by calling mono_thread_info_detach, guarded by its own GC state. The
    # portable loader currently delivers only process attach. Notify Mono
    # on the exiting guest thread, with its TEB/TLS still alive, before the
    # Win32 thread handle is signaled. This also covers explicit ExitThread
    # and host-created callback threads registered through the APC key.
    detach = """static __thread int pharaoh_mono_detach_sent;
static void pharaoh_mono_thread_detach(Waitable *object) {
    if (pharaoh_mono_detach_sent || object != apc_thread || !rt_cur_ctx) return;
    pharaoh_mono_detach_sent = 1;
    u64 mono = rt_module_handle("mono-2.0-bdwgc.dll");
    if (mono != 0x1f480000000ull) return;
    const u64 args[3] = {mono, 3 /* DLL_THREAD_DETACH */, 0};
    rt_guest_call(rt_cur_ctx, mono + 0x1050, 3, args);
}
"""
    threads = replace_once(threads, "static void finish_thread(Waitable *w, u32 code) {",
                           detach + "\nstatic void finish_thread(Waitable *w, u32 code) {"
                           "\n    pharaoh_mono_thread_detach(w);")
    interpreter = stronghold["stronghold_interpreter"]()
    interpreter = replace_once(
        interpreter,
        "caller == 0x1f480070794ull || caller == 0x1f480070771ull ||\n"
        "            caller == 0x1f48036eb96ull",
        "caller == 0x1f480207154ull",
    )
    linker = shutil.which("ld64.lld")
    if not linker:
        raise ValueError("ld64.lld must be on PATH")
    env = os.environ | {"PCNATIVE_DEPS_ROOT": str(deps), "MACOSX_DEPLOYMENT_TARGET": "26.6"}

    def run(arguments, **kwargs):
        return subprocess.run(arguments, cwd=REPO, env=env, check=True, **kwargs)

    dry = run(["make", "-n", "PCNATIVE_STATIC_ONLY=0", "link", f"GEN={generated}", f"OUT={output}"],
              capture_output=True, text=True).stdout
    _, _, _, cc, ldflags, *objects = shlex.split(
        next(line for line in dry.splitlines() if line.startswith("./tools/link.sh ")))
    runtime = [obj for obj in objects if obj.startswith("build/rt/")]
    run(["make", f"-j{jobs}", *runtime])
    compiler = shlex.split(cc)

    def compile_object(source, target, *flags):
        run([*compiler, *flags, "-c", source, "-o", target])

    guest = [generated / Path(name).with_suffix(".o") for name in report["sources"]]
    guest.append(generated / "recomp_table.o")
    if any(not obj.is_file() for obj in guest):
        raise ValueError("Compile the generated ARM64 objects before linking the Mono host")
    with tempfile.TemporaryDirectory(prefix="pharaoh-host-", dir=output.parent) as temp:
        host = Path(temp)
        replacements = {}
        zydis = deps / "third_party/zydis"
        overrides = {
            "threads": (threads, ["-DPCNATIVE_FRONTIER_DXMT=1"]),
            "seh": (stronghold["stronghold_unwind"](), []),
            "interp": (interpreter, ["-O3", f"-I{zydis / 'include'}",
                       f"-I{zydis / 'zycore-include'}", "-DZYDIS_STATIC_BUILD", "-DZYCORE_STATIC_BUILD"]),
        }
        for unit in ("runtime", "user32", "steam"):
            flags = "-DPCNATIVE_OFFLINE_GAME=1" if unit == "steam" else "-DPCNATIVE_FRONTIER_DXMT=1"
            target = host / f"{unit}.o"
            compile_object(REPO / f"runtime/{unit}.c", target, flags)
            replacements[f"build/rt/{unit}.o"] = target
        for unit, (source, flags) in overrides.items():
            path = host / f"{unit}.c"
            path.write_text(source)
            target = path.with_suffix(".o")
            compile_object(path, target, *flags)
            replacements[f"build/rt/{unit}.o"] = target
        dxmt = host / "dxmt_host.o"
        compile_object(FRONTIER / "dxmt_host.m", dxmt, "-fobjc-arc")
        marker = f"void f_{MONO_BASE + profile.push_all_stacks:x}(Ctx *c) {{"
        matches = [path for path in generated.glob("recomp_mono_*.c") if marker in path.read_text()]
        if len(matches) != 1:
            raise ValueError("Expected one generated Boehm stack scanner")
        original = matches[0]
        header, contents = original.read_text().split("\n", 1)
        patched = host / original.name
        patched.write_text(header + "\nextern void rt_frontier_gc_push_native_stacks(Ctx *);\n" +
                           replace_once(contents, marker, marker +
                               "\n    if (!c->resume_target) rt_frontier_gc_push_native_stacks(c);"))
        target = patched.with_suffix(".o")
        compile_object(patched, target, "-O1", "-fno-global-isel", "-mllvm",
                       "-aarch64-enable-copyelim=false", f"-I{generated}")
        guest[guest.index(original.with_suffix(".o"))] = target
        pending = host / output.name
        run([*compiler, f"--ld-path={linker}", *shlex.split(ldflags), "-o", pending,
             *guest, *[replacements.get(obj, obj) for obj in objects], dxmt])
        stronghold["extend_mach_stack"](pending)
        frameworks = output.parent / "Frameworks"
        tools = runpy.run_path(str(REPO / "tools/package_app.py"))
        libraries = tools["bundle_dylibs"](
            str(pending), str(frameworks), [],
            search_paths=(str(deps / "native-deps/install/lib"),
                          str(deps / "wintomac/third_party/vkd3d/install/lib"),
                          str(deps / "wintomac/third_party/spirv-cross/install/lib")),
        )
        run(["/usr/bin/install_name_tool", "-delete_rpath", "@executable_path/../Frameworks",
             "-add_rpath", "@executable_path/Frameworks", pending])
        for name in libraries:
            library = frameworks / name
            run(["/usr/bin/codesign", "--force", "--sign", "-", library])
            run(["/usr/bin/codesign", "--verify", "--strict", library])
        run(["/usr/bin/codesign", "--force", "--sign", "-", pending])
        run(["/usr/bin/codesign", "--verify", "--strict", pending])
        pending.replace(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("generated", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--deps", type=Path, default=os.environ.get("PCNATIVE_DEPS_ROOT"),
                        required="PCNATIVE_DEPS_ROOT" not in os.environ)
    parser.add_argument("-j", type=int, default=8)
    args = parser.parse_args()
    link(args.generated.resolve(strict=True), args.output.resolve(), args.deps.resolve(strict=True), args.j)


if __name__ == "__main__":
    main()
