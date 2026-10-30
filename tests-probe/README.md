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

Direct-return result-pointer control (measured 2026-10-29): `zcall-result-chain-alias.zig` runs
`leaf -> middle -> outer` with `Result = u32` and every layer `return zcall ...`. It is the
positive control for the caller-owned result location: the same pointer is threaded through the
chain and ends at the spawned task's `state.done` payload, with no intermediate result slot.

| file | shape | measured | purpose |
|---|---|---|---|
| `zcall-result-chain-alias.zig` | all-direct-return `zcall` chain, runtime-bit result | PASS | result pointer aliases to `state.done`; no copy |

See `docs/discussions/2026-10-28-zst-comptime-edge-review.md` §10.6 for the AIR, LLVM IR, and
assembly evidence. This control does not cover zero-bit results or a layer with an intermediate
consumer/conversion; those break the alias chain.

Known-failure batch: zero-bit zfn parameters (`./work/run-probe.sh zfn-param`). These are red
until the frame-slot mismatch described in `docs/open-issues.md` and
`docs/discussions/2026-10-28-zfn-param-support-review.md` is fixed; they are expected to become
the regression pins for that fix. Keep them at the top level: `run-probe.sh` only scans
`tests-probe/*.zig`, so a subdirectory would not be executed by the matrix.

| file | shape | current | target |
|---|---|---|---|
| `zfn-param-empty-spawn.zig` | `f(e: Empty, x: u32)` via `@spawn` | RUNFAIL (done=1) | PASS (11) |
| `zfn-param-empty-zcall.zig` | same via `zcall` | RUNFAIL (done=1) | PASS (11) |
| `zfn-param-empty-middle.zig` | `f(a, e: Empty, b)` via `@spawn` | RUNFAIL (300) | PASS (307) |
| `zfn-param-empty-pointer.zig` | `f(e: Empty, p: *u32)` via `@spawn` | RUNFAIL (null deref) | PASS (77) |
| `zfn-param-void.zig` | `f(v: void, x: u32)` via `@spawn` | CRASH (`lowerValue(.void)`) | PASS (11) |
| `zfn-param-void-zcall.zig` | same via `zcall` | CRASH (`lowerValue(.void)`) | PASS (11) |
| `zfn-param-single-value-enum.zig` | single-variant enum first | CRASH (`intType`) | PASS (11) |
| `zfn-param-single-value-union.zig` | single-variant union first | CRASH (`lowerType(.u0_type)`) | PASS (11) |
| `zfn-param-zero-array.zig` | `f(a: [0]u8, x: u32)` | RUNFAIL (1) | PASS (11) |
| `zfn-param-generic-zero-type.zig` | `pack(comptime T, v: T, fallback)`, `T = Empty` | RUNFAIL (0) | PASS (10/20) |
| `zfn-param-anytype-zero.zig` | `anytype` deduced as `Empty` | RUNFAIL (1) | PASS (11) |
| `zfn-param-zero-bit-last.zig` | `f(x, e: Empty)` control | PASS (accidental) | PASS |
| `zfn-param-comptime-zero.zig` | comptime zero-bit value/type control | PASS | PASS |

## ZST / comptime edge batch (first measured 2026-10-28)

These staging probes came from the read-only ZST/comptime review. `zst-` and `comptime-param-`
were run after the build finished. `zst-` includes `comptime-param-zst-after-runtime` because that
filename also matches the keyword.

```text
first batch (23 cases below):       pass=18 reject=3 crash=2
./work/run-probe.sh comptime-param- pass=5  reject=0 crash=0 (total=5)
```

The red shapes fall into three classes. A later runtime-value batch (below) showed that some
PASS rows here are literal/OPV masks rather than backend-safe paths:

- `zst-return-one-enum` / `zst-zcall-one-enum`: CRASH in `intType` via `airStore -> lowerValue -> enum_tag`;
- `zst-yield-empty-use` / `zst-zcall-empty-two-uses`: REJECT at `emit-verify-dominance` because
  the zero-bit value is used without a definition;
- `zst-loop-switch-one-enum`: REJECT by name (`body-walk-loop-switch-zero-width`) for a legal
  switch with a case item.

Result path:

| file | shape | measured | target |
|---|---|---|
| `zst-return-empty-array.zig` | `Result = [0]u8` through `@spawn` | PASS | PASS |
| `zst-return-one-enum.zig` | `Result = enum { only }` | CRASH (`intType`) | PASS |
| `zst-return-one-union.zig` | `Result = union(enum) { only: void }` | PASS (literal only; runtime variant CRASH) | PASS |
| `zst-return-optional-empty.zig` | `Result = ?Empty` | PASS | PASS |
| `zst-return-empty-error-union.zig` | `Result = error{}!Empty` | PASS | PASS |

`zcall` result delivery:

| file | shape | measured | target |
|---|---|---|
| `zst-zcall-empty-discard.zig` | discarded `zcall` result in a `u32` parent | PASS | PASS |
| `zst-zcall-empty-discard-void.zig` | discarded `zcall` result in a `void` parent | PASS | PASS |
| `zst-zcall-empty-two-uses.zig` | zero-sized result passed to two plain calls | REJECT (`emit-verify-dominance`) | PASS (2) |
| `zst-zcall-empty-ret.zig` | zero-sized result returned directly | PASS | PASS |
| `zst-zcall-empty-store.zig` | zero-sized result stored in a local | PASS | PASS |
| `zst-zcall-one-enum.zig` | one-variant enum result consumed by a plain call | CRASH (`intType`) | PASS (1) |

Yield values, locals, and aggregates:

| file | shape | measured | target |
|---|---|---|
| `zst-yield-empty-use.zig` | zero-sized `ResumeArg` used after `@yield` | REJECT (`emit-verify-dominance`) | PASS (1) |
| `zst-yield-one-enum.zig` | one-variant enum `ResumeArg` switched after `@yield` | PASS | PASS (23) |
| `zst-yield-zero-array.zig` | `[0]u8` `ResumeArg`, length read after `@yield` | PASS | PASS (23) |
| `zst-local-address.zig` | address of a zero-sized local across `@yield` | PASS | PASS (17) |
| `zst-local-pointer.zig` | pointer to a zero-sized local written across `@yield` | PASS | PASS (1) |
| `zst-block-value.zig` | zero-sized if-expression value across `@yield` | PASS | PASS (1) |
| `zst-loop-switch-one-enum.zig` | loop switch on a one-variant enum with `continue` | REJECT (`body-walk-loop-switch-zero-width`) | PASS (3) |
| `zst-switch-one-enum.zig` | plain switch on a one-variant enum with a case item | PASS | PASS (30) |

Comptime parameter positions:

| file | shape | measured | target |
|---|---|---|
| `comptime-param-after-runtime.zig` | runtime, comptime type, runtime value | PASS | PASS (30) |
| `comptime-param-middle.zig` | runtime, comptime type, runtime | PASS | PASS (3) |
| `comptime-param-zst-after-runtime.zig` | runtime, comptime zero-sized value, runtime | PASS | PASS (30) |
| `comptime-param-only.zig` | only comptime parameters; frame `params=0` | PASS | PASS (42) |
| `comptime-param-zcall-after-runtime.zig` | same order through `zcall` | PASS | PASS (30) |

Context and aggregate edges:

| file | shape | measured | target |
|---|---|---|
| `zst-ctx-empty-field.zig` | zero-sized `ZTaskContext` field read after `@yield` | PASS | PASS (1) |
| `zst-error-union-param.zig` | runtime parameter of type `error{}!Empty` | PASS | PASS (26) |
| `zst-slice-empty.zig` | `[]const Empty` parameter | PASS | PASS (3) |

## ZST runtime-value / consumer batch (measured 2026-10-28)

This batch separates literal/OPV results from values held in runtime locals, and adds consumer
shapes the first batch did not cover. It found that several first-batch PASS rows were masked by
Sema folding the value to a void/OPV constant.

```text
./work/run-probe.sh zst-scalar- zst-consumer- zst-yield-enum-call zst-yield-empty-store
pass=12 reject=3 crash=6 (total=21)

./work/run-probe.sh zst-   # both batches: pass=30 reject=6 crash=8 (total=44)
```

Masked controls (same type, runtime local instead of a literal):

| file | shape | measured | target |
|---|---|---|---|
| `zst-scalar-union-runtime-return.zig` | one-variant union from a runtime local | CRASH (`lowerType` union tag) | PASS |
| `zst-scalar-array-u0-runtime-return.zig` | `[1]u0` from a runtime local | CRASH (`lowerType` array child) | PASS |
| `zst-scalar-packed-u0-runtime-return.zig` | `packed struct { z: u0 }` from a runtime local | CRASH (`lowerType` packed backing int) | PASS |

These literally passed, so they are controls, not evidence that the runtime path works:

| file | shape | measured | target |
|---|---|---|---|
| `zst-scalar-array-u0-return.zig` | `[1]u0` literal return | PASS | PASS |
| `zst-scalar-packed-u0-return.zig` | `packed struct { z: u0 }` literal return | PASS | PASS |

Zero-bit scalar and aggregate values:

| file | shape | measured | target |
|---|---|---|---|
| `zst-scalar-u0-return.zig` | `Result = u0`, literal zero | CRASH (`intType(0)`) | PASS |
| `zst-scalar-u0-zcall.zig` | child returns `u0` through `zcall` | CRASH (`intType(0)`) | PASS |
| `zst-scalar-union-block.zig` | runtime union if-expression value across `@yield` | CRASH (`lowerType` union tag) | PASS |
| `zst-scalar-u0-local.zig` | `u0` local address/value across `@yield` | PASS | PASS |
| `zst-scalar-u0-field.zig` | `struct { z: u0, v: u32 }` local across `@yield` | PASS | PASS |
| `zst-scalar-u0-volatile-store.zig` | `u0` store through a volatile pointer | PASS | PASS |
| `zst-scalar-array-u0.zig` | `[1]u0` local across `@yield` | PASS | PASS |
| `zst-scalar-packed-u0.zig` | `packed struct { z: u0 }` local across `@yield` | PASS | PASS |
| `zst-scalar-enum-local-call.zig` | one-variant enum local consumed by a plain call | PASS | PASS |

Consumer shapes for zero-bit `@yield` / `zcall` values:

| file | shape | measured | target |
|---|---|---|---|
| `zst-consumer-single-call.zig` | one ordinary call consumes a zero-sized `zcall` result | REJECT (`emit-verify-dominance`) | PASS (1) |
| `zst-consumer-br-two.zig` | two block branches consume a zero-sized `zcall` result | REJECT (`emit`) | PASS (2) |
| `zst-consumer-switch-call.zig` | `switch` on a `zcall` void result with an else arm | PASS | PASS (1) |
| `zst-consumer-optional-wrap.zig` | zero-sized `zcall` result wrapped into `?Empty` | PASS | PASS (1) |
| `zst-consumer-volatile-store.zig` | zero-sized `zcall` result stored through a volatile pointer | PASS | PASS (1) |
| `zst-yield-enum-call.zig` | one-variant enum `ResumeArg` passed to an ordinary call | REJECT (`emit-verify-dominance`) | PASS (1) |
| `zst-yield-empty-store.zig` | zero-sized `@yield` value stored, then read after another yield | PASS | PASS (1) |

Reading:

- A zero-bit **store created by the z lowering pass** is the dangerous path: result delivery (`emitRetArm`), block
  delivery (`emitBrArm`), and child result delivery all reach `airStore` before the zero-bit store
  guard, so `lowerValue`/`lowerType` sees `u0`.
- Local stores that Sema can fold are safe-looking, but that does not cover a runtime union/packed
  value or a result store. Literal PASS rows must not be used as regression evidence for the
  runtime path.
- The zero-bit `zcall`/`@yield` value still needs an OPV materialization at every normal
  consumer; `uses` currently counts only `br`/`ret`/`store`, so one ordinary call is already
  enough to lose the value.

`coroutine-cost/` holds the task memory and resume cost instruments. It is not run-probe
runnable: the readings need `ReleaseFast`/`ReleaseSafe` (the engine compiles Debug), several rows
need `-lc` for the libc baseline, and each probe takes its workload from arguments. Run it through
`./work/suites/run-coroutine-cost-probes.sh [--slow] [keyword...]`; the numbers and their reading
live in `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`.

`cross-targets/` holds the fixtures the cross-compile matrix builds for other targets: a plain
control, a z probe, its BPF form, the Mach-O GOT-load pair, and the Node WASI runner. Not
run-probe runnable either: they are compiled for foreign triples, which is what
`./work/suites/run-cross-targets.sh` does. On the host, `run-probe.sh` would only build them for
the wrong target.

`multi-module-context/` is not run-probe runnable: the engine compiles one file per case, so the
two-module control is run directly from the repository root:

```sh
rm -rf work/tmp/mmc-cache work/tmp/mmc-gcache
./build/stage3/bin/zig build-exe --dep b \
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
