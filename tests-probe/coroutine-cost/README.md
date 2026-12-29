# tests-probe/coroutine-cost -- task memory and resume cost

Measurement instruments, not assertions: each probe prints its reading and exits 0, and the runner
reports build or run failures. The probe table, protocol, and readings live in
`docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md` (§2.2 and §2.4).

The `run-probe.sh` engine compiles Debug and passes no arguments, so this corpus runs through
`./work/run-coroutine-cost.sh [--slow] [keyword...]` instead: per-resume rows need
ReleaseFast/ReleaseSafe, allocator rows need `-lc` for the libc baseline, and each probe takes its
workload from arguments. The runner builds under `work/tmp/coroutine-cost/`.

The C++ rows read the external prototype tree at `$ZTASK_SRC` (default `~/ztask/src`) and are
skipped when it is absent.
