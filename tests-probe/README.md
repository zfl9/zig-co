# tests-probe -- probe staging area (version-controlled)

> A probe = an untriaged tricky-construct minimal repro. **What is not promoted is not booked;
> this directory is routinely emptied.** Retired 2026-09-12: 118 PASS -> tests/ (all stayed
green), 13 REJECT -> tests-reject/ (12 guards + 1 NYI tentative); **no cases remain**. The
> item17 cancel-unwind pin lived here until it was judged a product bug, and now sits in
> `tests-bug/cancel-defer-unwind.zig` (runfail, G6 group there); the boundary AIR forensics
> note moved to `docs/discussions/2026-09-05-bnd-loop-air-shape.md`. The directory now holds
> only this README, kept as the probe-workflow record.

## Reopened 2026-09-14: catch fallback shape boundary

`cs-if-fallback.zig` (REJECT) reopens the staging area as a boundary marker, not an inbox case: a
`z_call ... catch` whose fallback is a general expression (`catch |err| if (...) v1 else v2`) is
rejected, while a constant fallback (`catch 7`, covered by `tests/zfn-const-catch.zig` and friends)
passes. The constant/expression boundary was measured by contrasting this probe against a
constant-fallback twin (since deleted as redundant) and against `tests-bug/catch-errswitch-cross.zig`
(switch fallback); the second phase of the catch work must admit arbitrary pure value code in the
container's error arm, at which point this probe promotes.

**Graduated 2026-09-16** to `tests/zcall-catch-if-fallback.zig` (the same promotion the paragraph
above called for, and the run assertion checks the hand-computed 112). What admitted the shape was
the station side rather than the catch side: a function whose stations call children with different
frames now shares one child slot sized for the largest of them, so `worker` no longer falls back
when it calls both `maybe` (error union) and `yield_leaf` (void). The directory holds only this
README again.

## Graduated 2026-10-17: the switch-dispatch shape boundary

Seven probes staged the `switch ... continue :label` shape in a z_fn body (`switch-continue-param`,
`-local`, `-aggregate-ret`, `-resume-value`, `-spill-value`, `-spill-after-suspend`, `-spill-call`),
each carrying the assertion it needed; the diagnostic-wording step (`bc760254`) had them rejected with
a message naming the construct. The lowering landed in `55fe7e9c`, all seven passed untouched, and
they moved to `tests/` together with four new shapes: `-nested`, `-station-operand`, `-case-suspend`
(a suspension inside a case body, plus a canceling variant) and `-break-mixed`. The directory holds
only this README again.

## Staged 2026-10-17: the wide-body timing class

Four probes measure compile time rather than semantics, so beyond compiling and running they carry
no assertion: `perf-wide-arms-400.zig` (four hundred arms sharing one condition, 801 AIR bodies) and
`perf-wide-sequence-400.zig` (four hundred sequential aggregates with a suspension after them), each
with a `-plain` twin of the same source shape whose function never enters the pass -- that twin is
what says the cost sits in the pass and not in the frontend. Both are compile-heavy by design on
builds before the fix that measured them, so they are selected explicitly: `./work/run-probe.sh -j8
perf-`. Their numbers and the instrument live in `docs/zpass-perf-baseline.md` section 2.6, and the
mechanism they measured in `docs/review-report.md`.

## Triage flow (finalized in V73.5)

```bash
./work/run-probe.sh -j8            # six-word matrix: PASS / REJECT / COMPILED / RUNFAIL / TIMEOUT / CRASH
./work/run-probe.sh -j8 keyword    # subset (filename substring match)
```

| Verdict | Meaning | Goes to |
|---|---|---|
| PASS | Compile + run succeed (assertions live inside the probe) | Promote to `tests/` (semantic naming) |
| REJECT | Graceful compile-time rejection | Correct-by-semantics rejection -> `tests-reject/` (// error: annotation); over-strict guard -> fix |
| CRASH | Compiler crash (128+signal: SIGABRT/SIGSEGV/SIGKILL, or panic/ICE in the log) | `tests-bug/` (symptoms + first-judgment comments) |
| TIMEOUT | Compile exceeded the compile budget | Compiler hang / oversized case -> investigate |
| RUNFAIL | Run failure/timeout/assertion failure | Wrong values or run-time crash -> `tests-bug/` |

Probe template: `const std` + z_fn (a tricky construct spanning @yield) + main assertion
(`if (got != WANT) return error.SnapshotViolation`) -- a PASS carries its own promotion assertion.

**Promotion verification discipline**: pure case add/remove (probe promotion/filing, no compiler code
touched) needs only a run-probe keyword-filter subset run, never the full matrix; the full matrix
matrix is reserved for mechanism changes (see docs/conventions.md §2).

## z-pass probes (2026-09, semantic rollout on the z-pass branch)

> Convention: `work/tmp/` is scratch paper (GC + gitignore); every syncable probe lives here.
> Each file-header comment states the expected result. `TODO (LLVM)` = Sema passes, z_lower
expansion pending. Driver: `./work/run-probe.sh -j8` (PASS = compile + RUN = 0; a REJECT
message is itself the assertion).

### L2a/L2b runtime closed loop (link success + RUN=0)
- l2a-spawn0 / l2a-spawn-yielded / l2a-spawn-ifcond / l2a-spawn-param (void R)
- l2b-r-done (non-void R; spawn yield + resume done, out==99 + payload==7, P0b closed loop)
### L2c resume (caller-side expansion, RUN=0)
- l2c-resume-min (void R + empty ResumeArg; yield->resume->done)
- meta-custom-result-fd (non-void R + a real ResumeArg landing in its slot; re-greened)
### L2c-yield value materialization (callee side, RUN=0)
- l2c-yield-arg (ld0 direct link: used in the immediately following chunk, loaded at the resume point)
- l2c-yield-spill (frame path: used chunks apart, still yields the first value after the second-resume rewrite)
### L2c-cancel (caller side, RUN=0)
- l2c-cancel-min (two yields: cancel-driven + canceling flag set; second cancel skips while still yielded; resume finishes canceled)
- cancel-final-state (single yield: cancel drive lands terminal .canceled; the no-cancel control .done lives in l2c-resume-min)
### L2b generic instances (RUN=0)
- generic-spawn-two-instances (two-instance spawn; template registration + three-level instance fallback generic_owner owner_nav)
### L2d compositor chain (z_call, RUN=0)
- comp-passthrough-min (comp z_call leaf (with args) -> yield -> resume chain -> done)
- resume-cancel-literal-args (comp chain + literal @resume/@cancel pass-through; root drives the whole chain)
- comp-param-single-site (comp user params -> z_call args -> leaf global side effect, verified after the second resume)
- comp-two-sites-seq (sequential double z_call: A/B each advance through their own yield segments in order)
- comp-nested-passthrough (outer->inner->leaf nested chain; three resumes ride the whole chain up and down)
- comp-nested-with-tail (nesting + segment-tail code, g=5/6: tail code replicates per chain, runs once at the end)
- comp-midcode-between-sites (between-segment code: pre/mid/tail global side effects across two z_calls + in-segment def-use; repeated resumes never re-run)
- comp-plaincall-in-seg (plain call between segments: returning call with args + void-call dead values; Call extra deep-copy + remap)
- comp-arg-from-prev-seg (z_call arg points at a def in the immediately previous segment: setup-chain remap + re-dispatch-chain child-frame slot writeback)
- comp-arg-from-pre-seg (z_call(0) arg points at pre0: label-0 chain clone remap, resume_0 slot writeback)
- comp-nonvoid-ret-single (comp non-void R: single z_call void child actor, result pointer stored at each chain tail)
- comp-nonvoid-ret-two-sites (comp non-void R double z_call: pre/mid/tail coexisting with non-void R, done payload verified)
- comp-nonvoid-child-next-seg (z_call child actor non-void R: stack local + post-done load, result used in the immediately following segment)
- comp-nonvoid-mid-use (non-void z_call result used mid-chain + second z_call + comp's own R: precise R local)
- comp-nonvoid-cross-two-segs (zres unification: non-void pseudo-instruction results spanning 2+ segments -> precise R spill slots)
- argspill-cross-seg-arg (slice 3: z_call arg points at a cross-segment def -> frame-slot loads correct across the whole chain)
- comp-ret-spill-cross-segs (ret cross-segment def: seg0 def serves as the return value -> chain-tail frame load)
- comp-nested-nonvoid-u32 (deep nesting non-void R: outer->inner comp u32 chain + cross-segment spill)
- cancelrewind-comp-truncate (comp forced rewind: post-cancel z_calls never run, g stops at 11 + .canceled)
### locals spill slice 1 (in-segment def used cross-segment -> frame.locals slots, RUN=0)
- comp-spill-pre0-cross-calls (seg0 def x survives 2 z_calls -> tail-segment use; leafB takes no args)
- comp-spill-mid-cross-call (mid-segment def y crosses 1 z_call -> tail-segment use; leafB(100) with args)
- comp-spill-pre0-with-arg (seg0 def x crosses 2 z_calls + combined with an arg-carrying z_call(1))
- comp-nospill-arg-control (control group: no cross-segment def; arg-carrying chain behaves)
### Through Sema (awaiting pass expansion)
- task-anno-switch-arms (@Task annotations / all switch branches; no spawn driver)
### Rejections (the message is the assertion)
- rej-mix-yield-zcall / rej-zfn-empty / rej-call-zfn-plain / rej-zfn-address / rej-zfn-as-fnptr / rej-zcall-in-comptime / rej-zfn-no-body / rej-zfn-inline / rej-zcall-arg-missing / rej-zcall-arg-extra
### Upstream behavior anchors
- anchor-generic-positional-args (comptime params must pass positionally; single-arg `gen(u32)` instantiation is rejected upstream too)

### Boundary survey (bnd-*, P4 stage, 40 cases)

- **Each file-header comment is the spec** (expected result + hand-computed values); per-cut design
  and verdicts live in `docs/sessions/2026-09-05-zpass-step1.md §7.40-§7.53`.
- Families: if/else value flow (`bnd-if-*`) / defer-errdefer (`bnd-*-plain`, `bnd-*-suspend`) /
  while capture (`bnd-while-*`) / suspend-in-loop (`bnd-loop-*`, `bnd-for-yield`) /
  containers (`bnd-switch-yield`, `bnd-try-yield`, `bnd-nested-block`, `bnd-while-cond`) /
  value flow (`bnd-addr-local`, `bnd-slice-derive`, `bnd-errunion-ret`, `bnd-errdefer-fired`) /
  event loop (`bnd-event-loop`) / cross-suspend nested use points (`bnd-nested-def-use`, §7.53) /
  rejections (`rej-*`, see the "Rejections" section above).

## Upstream LLVM backend reachability (llvm-nyi-*, 2026-09-25, 10 cases, retired)

Ten probes pinned the reachability of the 15 real `todo(` sites in `codegen/llvm.zig` recorded as
B9 in `docs/zpass-open-issues.md`: five asm constraint rejections reached their sites, the two
bitcast sites stayed unreachable, and a well-formed asm control passed. Measured `pass=4 reject=6`,
every verdict matching the header it was written against.

**Retired the same day, with the staging area.** They were not z-pass cases -- an `asm` inside a
`z_fn` never reaches `airAssembly`, which is why the corpus shows zero hits -- and a suite in
forward mode is not the place for six cases whose expected outcome is a compile error: every full
run would have re-raised them as over-strict-guard suspects. The findings, the five minimal
trigger shapes, and the reproduction notes live in `docs/zpass-open-issues.md` B9 and
`docs/zpass-roadmap.md` section 17.36; commit `d6d91959` holds the probes themselves. The cheap
guard against upstream drift is the todo census already recorded in B9
(`grep -n "\.todo(" work/zig-src/src/codegen/llvm.zig`, expect 15 real sites plus the one
`FuncGen::todo` forwarder).

## History

- V73.5 wave 6, 12 probes (replay-recompute boundary mapping + crash-point variants):
  4 PASS promoted (atomic-store/comptime-if-expr/replay-fncall/
  add-overflow); 8 booked:
  - **Replay-recompute confirmed x4**: u32 arithmetic / elem+arithmetic / compare / shift bin_op const
    bindings go cross-segment through slot-reference recomputation throughout (got 10/10/5/20 vs want
    2/2/2/4) -- pure loads and plain calls excepted; the boundary mapping converges on "bin_op results
    never land in a value slot"
  - **replay-load-chain**: chained-reference const (w=v*2 with v bound first) -> compiler
    panic (a new crash point, detonating earlier than any wrong value)
  - **custom-generic-method**: SYM-ZERO minimal repro (user-level generic method)
  - **union-param**: the dead-track param family crashes 3/3 (erru/optional/
    union); basic params are fine
  - **container-readonly**: read-only containers crash too -- judged a value-preservation
    root cause
- V73.5 batch 5, 11 probes (unmanaged containers / cross-segment params / @panic / state machines / negatives):
  3 PASS promoted (panic-zfn-safe/state-machine/enum-param); 7 booked
  (neg-arith, **2nd case of the wrong-value family**, 94 vs 42 -- bin_op const bindings replay-recompute
  instead of value-snapshotting, same root cause as errset-merge; alloc-free/slice-param
  = SYM-ZERO generic-method family cases 5-6; errunion-param/optional-param =
  ZFN dead-track crashes -- witnessed by leftover instrumentation at CodeGen.zig:185565; unmanaged-
  arraylist/unmanaged-hashmap = container family cases 3-4 -- unmanaged crashes too);
  panic-zfn-probe behavior observation: in-task @panic -> the process SIGABRT message is normal
  (matches Zig semantics, not silent -- will not fix). Leftover ungated instrumentation on record:
  CodeGen.zig:185565 (dead-track) + ZigObject.zig:846 (SYM-ZERO); clean up when handled together.
- V73.5 batch 4, 15 probes (iterator state machines / sort / arena / @fieldParentPtr /
  SIMD shuffles / pointer<->integer / union arrays / big unions / unbounded pointers / catch
  chains / errdefer): 9 PASS promoted (array-union/big-union/catch-chain/errdefer/
  field-parent-ptr/manyitem-ptr/ret-frame-ptr/sort-slice/
  tokenize-loop); 5 CRASH booked (crypto-random/split-iterator/
  arena-alloc = **SYM-ZERO recurrence** -- a generic-method call-collection gap, 5th case of
  the p14 family; int-ptr-roundtrip = the guard's own error path self-crashing, zSnapshotViolationFail
  at Sema.zig:5556; shuffle-splat = zirShuffle resolveType poison unwrap
  at Sema.zig:29412); comptime-len-array gracefully rejected into tests-reject (function-called
  length arrays count as generic -- improvement direction noted).
- V73.5 batch 2, 14 probes (aligned / volatile / reinterpreted pointers, enum/float conversions,
  asm, SIMD reductions, memset, comptime unrolling, optional pointers, sentinel slices,
  nested generic containers): 13 PASS promoted to tests/ (aligncast/asm/comptime-var/
  enumfromint/float-roundtrip/intfromenum/memset/muladd/optional-ptr/
  ptrcast/reduce/sentinel-slice/volatilecast); 1 RUNFAIL booked
  (nested-generic container crash). Plus 1 newly found compile-time bug:
  a scrambled-type rejection of `const v = <@ptrCast pointer>.*` inside z_fn (booked as const-deref-
  binding, unrelated to cross-segment) -- batch 2 ran entirely on the run-probe.sh six-word
  matrix + plain/z_fn minimal contrasts (t1-t8), zero hand-assembled command lines.
- V73.5 batch 1, 14 probes: 9 PASS (vector/zip-for/memcpy/constcast/call-mod/
  packed-union/fp-call/@field/@setRuntimeSafety all healthy, promoted to tests/),
  1 REJECT (packed bit fields -> tests-reject), 4 bugs (panic x3 + segfault x1
  -> tests-bug/). Verdict: everyday tricky-construct coverage expanded markedly, with guards
  misfiring on no normal construct; 4 new bugs await fixes.
