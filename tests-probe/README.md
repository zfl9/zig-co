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
| `perf-wide-arms-400.zig` / `-ordinary` | 400 arms sharing one condition / same shape outside the pass |
| `perf-wide-sequence-400.zig` / `-ordinary` | 400 sequential aggregates with a trailing suspension / ordinary twin |
| `perf-deep-100-{buried,top,ordinary}.zig` | 100 nested runtime `if`s; suspend point innermost, after the nest, or absent |
| `perf-suspend-point-dense-100.zig` | 100 suspend points in one loop |

Shape probes (each header states its expected result or rejection):

| file | purpose |
|---|---|
| `void-switch-ordinary.zig` | ordinary-function control: the backend's jump-table planning assumes a runtime-bits operand and a non-empty case list, so a zero-bit or `else`-only `loop_switch_br` panics; `tests/zst-loop-switch-*` pins the same shapes inside the pass |
| `zcall-loop-reuse.zig` | a zcall site inside a `while` body is re-entered after each callee completes; the child frame is reused across iterations (foundation for a suspendable `next`) |
| `zcall-while-condition.zig` | a zcall in a `while` condition, the `for_cond` analog: a resumed call continues into the branch that decides whether the body runs |

Zcall result reads (`./work/run-probe.sh -j2 zcall-result`): a call result's storage is written by
the callee before the caller resumes -- the caller's body holds no store to it -- so its reads share
a load the way a resume value's do. `serveCallResultReads` groups both `.stack` and `.frame` reads the
same way -- at an anchor that dominates its readers: the earliest reader of a body, a `block`/`inline`
body's reader whose only exits follow it, or a reader in an ancestor body; one per loop preheader, one
per reader when no earlier anchor covers it. `.direct` (a loop-switch slot) groups within the case body
and the blocks it dominates, because a re-entry writes another operand into the slot: the load cannot
move in front of the loop, but a body's members run in order and a dispatch that re-enters from the
head re-runs its earliest reader (and the load) first. Two probes below measure that boundary:
`zcall-result-dispatch-two-reads` is the `.direct` shape (its pin is
`tests/zfn-call-result-load-dispatch.zig`), and `zcall-result-labeled-block` is the labeled-block
shape, now sharing one load (its pin is `tests/zfn-call-result-load-labeled-block.zig`; the reverse
with the `break` before the block reader is `...-labeled-block-break`, and the parent-before-child
shapes are `...-parent-arm` and `...-parent-loop`).

| file | shape | measured |
|---|---|---|
| `zcall-result-two-reads.zig` | two readers of one result in one segment | `call-result-placement stack=1`; `call-result-load readers=2 loads=1 body_first`, and the caller's IR holds one load at the earlier reader |
| `zcall-result-across-call.zig` | a second `zcall` between the result and its reader | `total=2 stack=1 frame=1`: the framed gear (`continuation`, one reader) beside the stack gear (`def_reader`), one load each |
| `zcall-result-frame-if-arms.zig` | a framed result read in the two arms of an `if`, beside a stack result read the same way | Debug: the framed one `continuation readers=2 loads=2` and the stack one `def_reader readers=2 loads=2`, one per arm body; with no parent reader before the `if` that per-arm shape is the trade `closed-issues.md` records (a parent reader would cover both, as `zfn-call-result-load-parent-arm` pins). `-OReleaseFast`: the framed pair is one load again (the arms share it, the two computations select), so at the release level that static saving is LLVM's, not the placement's |
| `zcall-result-one-conditional-read.zig` | one reader of a stack result, inside an `if` arm | `def_reader readers=1 loads=1` with the load inside the arm: a single reader is its own anchor, so the load runs only where the value is read |
| `zcall-result-entry-early-exit.zig` | two readers of a stack result, both behind `if (flag == 0) return 0` | `body_first readers=2 loads=1` with the load behind the `flag` test, at the earlier reader: a drive that returns early runs no load. A segment-entry anchor used to stand in front of the test and pay it |
| `zdirect-one-reader-loop.zig` | one reader of a direct resume value inside a loop body | `resume-value-load container readers=1 loads=1`: the load sits in the loop's preheader, one per loop entry, where a reader anchor would run it once per iteration |
| `zcall-result-one-reader-loop.zig` | the same shape for a stack call result | `call-result-load container readers=1 loads=1`, likewise in the preheader; the preheader guard accepts the `zcall` continuation together with the dispatch entry |
| `zcall-result-loop-resume-refused.zig` | a loop whose body holds a `zcall`, so a drive can resume inside the loop | `call-result-load continuation readers=2 loads=2`: a loop-carried path crosses the body's suspend, so the two reads split, and both loads stay inside the loop. The preheader is refused because the inner call's continuation is a drive root inside the container; hoisting either load in front of the loop would leave the resumed drive reading a load that never ran |
| `zcall-result-dispatch-two-reads.zig` | a `zcall` result used directly as a `continue :sw` dispatch operand and read once more before that dispatch | `call-result-placement direct=1`; `call-result-load body_first readers=2 loads=1`: both reads stand in the case body behind the call's continuation and before the dispatch, so one load at the earlier reader serves both; the delivery's own suspension does not separate them, a second one would. The pin is `tests/zfn-call-result-load-dispatch.zig` |
| `zcall-result-block-and-parent.zig` | a `zcall` result read inside an anonymous `{ ... }` block and after it | `body_first readers=2 loads=1`: an anonymous block does not open a body, so `groupByBody` already shares the one load |
| `zcall-result-labeled-block.zig` | the same shape with a labeled block whose reader stands before the only `break` | `body_first readers=2 loads=1`: the block reader's load dominates the parent read and serves both. The pin is `tests/zfn-call-result-load-labeled-block.zig`; the reverse, with the `break` before the block reader, stays `def_reader 2/2` in `...-labeled-block-break` |

Parameter loads (`./work/run-probe.sh -j2 zparam-`): the parameter half shares one load at the
covering anchor (the same body, or a block/ancestor reader that dominates the rest), the way the
frame-slot half does. The probe keeps that rule visible: the
two loads after the first reading were what the placement emitted before the body grouping existed.

| file | shape | measured |
|---|---|---|
| `zparam-read-three-times.zig` | one parameter read three times in one block, behind a suspension | one `load i32` in the caller's body, in `pre` and in `opt` alike, read by all three uses; before the body grouping the same shape carried three |

Frame-slot shapes evaluated for the load census (`./work/run-probe.sh -j2 zspill-`):

| file | shape | measured |
|---|---|---|
| `zspill-one-reader-loop.zig` | one reader of a spilled value inside a loop body | `register-value-load container readers=1 loads=1`: the preheader rule does not need a second reader, so one load serves the loop at one execution per entry |
| `zspill-arm-and-join.zig` | the same resume value read in an `if` arm and again after the join | `resume-value-load continuation readers=2 loads=2`: the two readers are in the two arms, and neither arm's anchor can serve the other; a parent reader before the branch would be a covering anchor (the call-result pin `zfn-call-result-load-parent-arm`), without one each arm keeps its own load |

Resume-value gears (`./work/run-probe.sh -j5 resume-value`; `resume-value-placement` and the
`resume-value-load` readings below are what the probes print): the gear of a `@yield()` resume value is
`direct` (the read loads the driver's `.resuming` payload, no slot) or `frame` (the save at the
yield's continuation fills a `locals` slot), and it is decided per yield by
`SlotLayout.zInstResultStaysInSegment` — one reader beyond a suspension is enough for the frame.

| file | shape | measured |
|---|---|---|
| `resume-value-direct-switch.zig` | `switch (@yield())` | `total=1 direct=1`; the switch operand loads the payload |
| `resume-value-loop-body.zig` | yield in a loop, read right after its continuation | `total=1 direct=1`; the loop's own vars are `alloc` frame (`reason=crosses_suspend`), which is a different gear |
| `resume-value-two-yields.zig` | two yields, one `add` reads both | `total=2 direct=1 frame=1`; `resume-value-load: anchor_kind=continuation readers=1 loads=1` for the first |
| `resume-value-var-local.zig` | `var v = @yield(); v.xx = 10;` | `total=1 direct=1` and `alloc-placement frame=1`: the assignment writes the promoted local, not the resume value |
| `resume-value-var-second-yield.zig` | the reader is the store `v = x` after a second yield | `total=2 direct=1 frame=1`; the framed value's one load sits at its continuation |
| `resume-value-call-same-ref.zig` | `add(v, v)` on a framed value | `readers=1 loads=1`: one record naming the value twice is one reader (`UsersIndex` keeps one edge per `(def, user)`), and one redirect rewrites both operand slots |
| `resume-value-call-two-records.zig` | `add(v, v * 2)` on a framed value | `readers=2 loads=1` with `anchor_kind=body_first`: two ordered readers in one segment share the load |
| `resume-value-direct-two-records.zig` | the same two readers with a direct value | `total=1 direct=1`; one payload load at the earlier reader (`resume-value-load ... readers=2 loads=1 anchor_kind=body_first`), the same grouping the framed value takes |
| `resume-value-direct-if-arms.zig` | the same value read in the two arms of one `if` | `total=1 direct=1`; `resume-value-load ... readers=2 loads=2 anchor_kind=def_reader`, one per arm body -- the per-arm trade with no parent reader before the `if`, not a missed share |
| `resume-value-call-args.zig` | `add(@yield(), @yield())` | `total=2 direct=1 frame=1`: both values are operands of the one `call`, which runs behind the second yield, so the first is framed and the second stays direct |
| `resume-value-discarded.zig` | `_ = @yield();` | `total=1 direct=1` with `frame-bytes locals=0`: the value has no reader, so no slot, save or load -- the yield still parks |
| `resume-value-if-arm-after-yield.zig` | `if (v > 0)` after the yield, the arm reads `v` behind a second yield | `total=2 direct=1 frame=1`: one far reader is enough for the frame, and `resume-value-load readers=2 loads=2` because the two readers stand in different drives |
| `resume-value-var-after-yield.zig` | the same value flow with the `var` created after the yield | `alloc-placement stack=1` and `total=1 direct=1`: the alloca's own position decides the `var`'s gear, not the value's |
| `resume-value-var-declared-first.zig` | `var` written before the yield, reassigned after | `alloc-placement frame=1`: here the storage really does hold a value across the drive, so the promotion is not over-conservative |

Direct-return result-pointer control (measured 2026-10-29): `zcall-result-chain-alias.zig` runs
`leaf -> middle -> outer` with `Result = u32` and every layer `return zcall ...`. It is the
positive control for the caller-owned result location: the same pointer is threaded through the
chain and ends at the spawned task's `state.done` payload, with no intermediate result slot.

| file | shape | measured | purpose |
|---|---|---|---|
| `zcall-result-chain-alias.zig` | all-direct-return `zcall` chain, runtime-bit result | PASS | result pointer aliases to `state.done`; no copy |

The `--debug-log z_lowering` reading is `call result delivery: direct=1 stack=0 frame=0` for both
`middle` and `outer`; the pre-opt AIR hands each layer's own result pointer to the next call, and the
spawned task's `state.done` payload receives the store. The chain only applies to results with
runtime bits: a zero-bit result takes no result pointer at all, and a layer with an intermediate
consumer or conversion breaks the alias.

Frame-size fixture (measured 2026-11-05): `zero-local-frame-size.zig` runs three zfns that differ
only in their locals (none, a zero-sized `Empty`, the same with `align(64)`). Read its
`frame-bytes:`/`frame-padding:` lines through
`ZIG_CO_ZFLAGS="--debug-log z_lowering" ./work/run-probe.sh zero-local-frame-size`; the readings
are quoted in `docs/perf-baseline.md` §2.17. It is not part of the `perf-` timing batch: that
prefix keys the probes run with `-j8 perf-`, while this fixture is read from `frame-bytes:` /
`frame-padding:` lines. It is a measuring instrument, not a correctness pin:
`tests/zst-local-address.zig` and `tests/frame-align-zero-sized-cross.zig` already cover address
stability and declared alignment.

| file | shape | measured | purpose |
|---|---|---|---|
| `zero-local-frame-size.zig` | base / zero local / zero local `align(64)` | PASS | frame size and padding of a zero-sized local; correctness is pinned by `tests/zst-local-address.zig` and `tests/frame-align-zero-sized-cross.zig` |

Parameter-load placement fixture (measured 2026-11-07): `param-load-natural-loop.zig` reads two stored
parameters inside a loop that does not suspend (the `@yield` sits after it), with the trip count a
runtime value so the loop cannot be unrolled away. It is the input of the reading that decides whether
the prologue-load tier survives: compile to pre-optimization IR, move the two prologue loads into
their reader blocks, rerun `opt -passes=default<O3>`, and check whether the loads were hoisted. That
reading, and the same steps applied to the suspending loop in `tests/zfn-param-sparse-read.zig`, live
in `docs/discussions/2026-10-28-zfn-user-params-and-abi.md`.

| file | shape | measured | purpose |
|---|---|---|---|
| `param-load-natural-loop.zig` | two stored parameters read inside a non-suspending loop with a runtime trip count | PASS | whether LICM hoists a per-reader load out of a natural lowered-zfn loop |

The zero-bit zfn parameter shapes are pinned in `tests/zfn-param-*`: a single-valued parameter takes
no frame slot, and the parameters behind it keep theirs. A probe that passes is a test that has not
been filed yet, so none of those shapes remains here.

## Zero-bit family

The `zst-*` and `comptime-param-*` batches that used to be staged here are pinned in
`tests/zst-*` and `tests/comptime-param-*`: result delivery (`u0`, one-variant enum/union,
`[N]u0`, packed, error-union and optional payloads), value containers, `zcall`/`@yield`
consumers (call arguments, branches, optional wrap, volatile store), zero-width locals and
aggregates, and zero-width/comptime parameters. Every reader of a value with no runtime bits
names that type's one value; no slot, store or load is made for it, and a zero-bit result hands
the child a null result pointer. The zero-width loop switch is pinned there too
(`tests/zst-loop-switch-*.zig`): the operand takes no slot and the case list folds to the first
case that carries an item or range, so the head branches without comparing anything; a case list
with no items at all leaves the comparison chain empty and the head branches straight to `else`.

`coroutine-cost/` holds the task memory and resume cost instruments. It is not run-probe
runnable: the readings need `ReleaseFast`/`ReleaseSafe` (the engine compiles Debug), several rows
need `-lc` for the libc baseline, and each probe takes its workload from arguments. Run it through
`./work/suites/run-coroutine-cost.sh [--slow] [keyword...]`; the numbers and their reading
live in `docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md`.

`cross-targets/` holds the fixtures the cross-compile matrix builds for other targets: an ordinary
control, a z probe, its BPF form, the Mach-O GOT-load pair, and the Node WASI runner. Not
run-probe runnable either: they are compiled for foreign triples, which is what
`./work/suites/run-cross-targets.sh` does. On the host, `run-probe.sh` would only build them for
the wrong target.

`iterator/` and `iterator-reject/` hold the `for` iterator protocol acceptance cases and
their expected compile-time rejections. The protocol is language behavior independent of the z
dialect, so the corpora stay out of `tests/` and `tests-reject/`; they run through
`./work/suites/run-iterator.sh` and `./work/suites/run-iterator-reject.sh`. The reject
corpus states each pinned diagnostic with the same `// error:` / `// note:` annotations the
annot gate reads in `tests-reject/`; both transcripts are gate input, so a wording change here
is a red gate rather than stale prose.

`multi-module-context/` is not run-probe runnable: the engine compiles one file per case, so the
two-module control is run directly from the repository root:

```sh
rm -rf work/tmp/mmc-cache work/tmp/mmc-gcache
./build/stage3/bin/zig build-exe --dep b \
  -Mroot=tests-probe/multi-module-context/a.zig -Mb=tests-probe/multi-module-context/b.zig \
  -femit-bin=work/tmp/mmc.out --cache-dir work/tmp/mmc-cache --global-cache-dir work/tmp/mmc-gcache
./work/tmp/mmc.out   # expects hook=A twice
```

`cross-module-inline/` is not run-probe runnable either: it measures whether the `-M` boundary
stops inlining, which needs a two-module compilation per arm. Its `README.md` holds the commands,
the readings, and the `-M` flag-order pitfall that decides the optimize mode.

## Triage flow

1. Reproduce with `./work/run-probe.sh <keyword>`; never hand-build the compiler command line.
2. Verdicts: PASS with a checked value → promote to `tests/` (strict assertion required);
   graceful reject → `tests-reject/` with `// error:`; wrong value or crash → `tests-bug/`;
   obsolete → delete.
3. A promoted probe leaves this directory; historical probe narratives belong in git log or a dated
   note under `docs/discussions/`, not in this README.
