# tests-probe -- probe staging area (version-controlled)

A probe is an untriaged minimal repro for a tricky construct. Probes are not a second test suite:
each one is either promoted with assertions, rejected into `tests-reject/`, booked in `tests-bug/`,
or deleted. The pool is expected to be small and current; a probe that is kept as a measuring
instrument is listed below.

## Current probes

Timing class (`./work/run-probe.sh -j8 perf-`; numbers live in
`docs/perf-baseline.md` §2.6–§2.8):

| file | shape |
|---|---|
| `perf-wide-arms-400.zig` / `-plain` | 400 arms sharing one condition / same shape outside the pass |
| `perf-wide-sequence-400.zig` / `-plain` | 400 sequential aggregates with a trailing suspension / plain twin |
| `perf-deep-100-{buried,top,plain}.zig` | 100 nested runtime `if`s; suspend point innermost, after the nest, or absent |
| `perf-suspend-point-dense-100.zig` | 100 suspend points in one loop |

Shape probes (each header states its expected result or rejection):

| file | purpose |
|---|---|
| `void-switch-plain.zig` | upstream control for the zero-width `loop_switch_br` operand |

`coroutine-cost/` holds the task memory and resume cost instruments. It is not run-probe
runnable: the readings need `ReleaseFast`/`ReleaseSafe` (the engine compiles Debug), several rows
need `-lc` for the libc baseline, and each probe takes its workload from arguments. Run it through
`./work/tools/run-coroutine-cost-probes.sh [--slow] [keyword...]`; the numbers and their reading
live in `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`.

`multi-module-context/` is not run-probe runnable: the engine compiles one file per case, so the
two-module control is run directly from the repository root:

```sh
rm -rf work/tmp/mmc-cache work/tmp/mmc-gcache
./work/zig-src/build/stage3/bin/zig build-exe --dep b \
  -Mroot=tests-probe/multi-module-context/a.zig -Mb=tests-probe/multi-module-context/b.zig \
  -femit-bin=work/tmp/mmc.out --cache-dir work/tmp/mmc-cache --global-cache-dir work/tmp/mmc-gcache
./work/tmp/mmc.out   # expects hook=A twice
```

## Triage flow

1. Reproduce with `./work/run-probe.sh <keyword>`; never hand-build the compiler command line.
2. Verdicts: PASS with a checked value → promote to `tests/` (strict assertion required);
   graceful reject → `tests-reject/` with `// error:`; wrong value or crash → `tests-bug/`;
   obsolete → delete.
3. A promoted probe leaves this directory; historical probe narratives belong in
   `docs/sessions/` or git log, not in this README.
