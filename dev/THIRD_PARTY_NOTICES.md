# Third-party files in this repository

wintomac is MIT-licensed (see `LICENSE`). These vendored files keep their own licences; `CREDITS.md` lists every project wintomac uses or learned from.

| path | licence | what |
|---|---|---|
| `runtime/process_write_buffers.h` | MIT | macOS process-wide barrier approach adapted from [.NET minipal](https://github.com/dotnet/runtime/blob/main/src/native/minipal/memorybarrierprocesswide.c); notice in `licenses/dotnet-runtime-MIT.txt` |
| `tests/bench/miniz/` | MIT | miniz 3.0.2 (its LICENSE file is included), the benchmark's deflate workload |
| `third_party/vkd3d-patches/` | LGPL-2.1 | our patches to vkd3d, under vkd3d's licence |
| `tests/shaders/dx12_sm6_blobs.h` | LGPL-2.1 | shader blobs extracted from the vkd3d-proton v2.14.1 tests |

PCNative retains these notices and supplies the LGPL 2.1 text in `licenses/LGPL-2.1.txt`. Additional native graphics/audio dependencies are external build inputs; their notices must accompany locally packaged apps.
