# tests-probe/coroutine-cost -- task memory and resume cost

The probes that produced `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`.
They are measurement instruments, not assertions: each prints its reading and exits 0, and the
runner reports a build or run failure. The reading (and every caveat about it) lives in that
discussion; this directory only holds the code.

## Why a subdirectory

The run-probe engine compiles Debug and runs one file per case with no arguments. These probes
need the opposite: the per-resume numbers are only meaningful at `ReleaseFast`/`ReleaseSafe`,
the allocator rows need `-lc` for the libc baseline, and each probe takes its workload from
arguments. `run-probe.sh` therefore does not pick them up; use the runner below.

```sh
./work/tools/suites/run-coroutine-cost-probes.sh              # fast rows (a few seconds)
./work/tools/suites/run-coroutine-cost-probes.sh --slow       # + DebugAllocator/Debug rows
./work/tools/suites/run-coroutine-cost-probes.sh bench-resume chain-depth   # keyword filter
```

The runner builds into `work/tmp/coroutine-cost/` and leaves the repository alone. The C++ rows
read the external proto tree (`$ZTASK_SRC`, default `~/ztask/src`); without it they are skipped.

## Probes

| file | reading | discussion section |
|---|---|---|
| `bench-resume.zig` | single-task resume, `z` / `native` / same-process `pair` | §5.1, §5.2 |
| `bench-spawn.zig` | spawn + first drive + resume to terminal + free, against a raw alloc/free | §5.6 |
| `bench-round-robin.zig` | round-robin resume over 10..100k live tasks | §3.4, §5.5 |
| `bench-wide-dispatch.zig` | 64 sequential suspend points (the lowered zfn's jump table) | §5.4 |
| `chain-depth-{1,2,4,8,16}.zig` | one suspension per level through a `zcall` chain | §5.3 |
| `mem-shapes.zig` | resident bytes per task for minimal / medium / big frames | §4.1 |
| `task-sizes.zig` | head size/offsets and requested allocation bytes | §3.1, §4.3 |
| `head-offsets.zig` | field offsets of `@Task()` for the dominant shape | §3.1 |
| `head-result-*.zig` | head size per `Result`/`ResumeArg` payload | §3.1 |
| `head-ctx-growth.zig` | head size as the inline ctx body grows | §4.3 |
| `head-layout-proposal.zig` | u16-only vs canceling-move vs reordered head layout | §6.2, §10.2 |
| `head-align-cap.zig` | 64 KiB-aligned local: head, alloc_align, alloc_size; the u16 cap threshold | §10.3 |
| `promotion-tier-buffer.zig` | 1 KB buffer used before vs across the suspension | §6.5 |
| `promotion-tier-aggregates.zig` | scalar vs field-accessed struct local | §6.5 |
| `spawn-arg-copy.zig` | a 1 KB `@spawn` argument lands in the frame params slots | §3.3, §5.7 |
| `cpp/ztask-size.cpp` | `sizeof` of the C++ prototype's task base and one root | §3.5 |
| `cpp/ztask-nest.cpp` | `sizeof` of 1..5 nested `zcall` frames | §3.4 |

## Corpus level

The per-task footprint in §4.2 also needs the frame census of a full run:

```sh
ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-tests.sh -j16
python3 work/tools/census/census-frame-bytes.py "$(ls -td work/log/run-tests-* | head -1)"
python3 work/tools/census/census-corpus-footprint.py "$(ls -td work/log/run-tests-* | head -1)"
```

`census-corpus-footprint.py` adds the head and the allocator size class to each census frame; its
mapping and its +-2 B error budget are stated in the discussion's §2.3.
