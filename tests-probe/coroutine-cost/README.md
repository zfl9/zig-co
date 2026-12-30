# coroutine-cost -- task memory and resume cost

Each probe is a measurement instrument: it prints its reading and exits 0, and the runner reports
build or run failures. The probe table, protocol and readings live in
`docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` (§2–§6).

The `run-probe.sh` engine compiles Debug and passes no arguments. This corpus therefore runs
through `./work/run-coroutine-cost.sh [--slow] [keyword...]`: per-resume rows need
ReleaseFast/ReleaseSafe, allocator rows need `-lc` for the libc baseline, and each probe takes its
workload from arguments. The runner builds under `work/tmp/coroutine-cost/`.

The C++ rows read the external prototype tree at `$ZTASK_SRC` (default `~/ztask/src`); the runner
skips them when it is absent.
