# tests-bug -- booked bug exhibits (run-tests.sh does not scan this directory)

Each file is a minimal repro of a triaged bug awaiting a fix. Once fixed and verified: promote
it to `tests/` (with strict assertions) and remove it from this directory.

## Current status (re-probed 2026-09-12, run-bug.sh): **all graduated, directory holds no repros**

> Re-probe tool: `bash work/run-bug.sh [kw]` (replicates the run-probe four states over this directory).
> 2026-09-03 progress: 2 CRASHes (errunion generics) fixed by V84 and promoted; cancel-comptime-cond
> and stress turned out to be **wrong test assertions** (behavior was correct; fixed the assertions
> and promoted); nothing remains on the books (the 2 z_call generics graduated 2026-09-12, see below).

### On the books (2026-09-12 status + triage updates)

_None_ -- directory empty.

### Recently retired
- **cancel-comptime-cond-cross / stress-yield-zcall-mix-cross** (2026-09-03
  erratum): not bugs -- the test assertion wants were miswritten. cancel: got 11/22 (want 1/2
  ignored the post-yield +=); stress: got 31 (want 5 wrongly assumed a fixed leaf +1, while
  leaf(s)=s+1 actually grows exponentially). Fixed the assertions and promoted to tests/.
- **zfn-errunion-anytype-cross / zfn-errunion-comptime-type-cross** (V84):
  root cause: at generic-template declaration time `ret_ty=generic_poison` (`!T` coupled with
  anytype/comptime) -> the `zirFuncFancy` z_user_ret_ty branch calls zigTypeTag on poison ->
  InternPool unreachable. Fix: skip zigTypeTag on poison (store poison in z_user_ret_ty,
  re-evaluate at the instantiation point zSpawnInstantiateGenericZFn 11052). Promoted to
  tests/zfn-errunion-{anytype,comptime-type}-cross.zig (329/0).
- **generic-anytype-crash** (`z_fn f(val: anytype) @TypeOf(val)` with two @spawn instances)
  -> `LLVM ERROR: Broken module` / `r1.result=0` / `expected u32 found type`.
  Root cause: `param_anytype` (runtime anytype) instantiation was left out of dedup/frame synthesis:
  comptime_args only handled `param_comptime`, so `u32`/`f64` shared instance 23078;
  synth_map cut Zir with the wrong context after the cut (`typeof` crash); `zReloadUserParams` took
  `typeOf(arg)=type` instead of the concrete type. Fix (4 Sema sites + 1 PerThread site):
  comptime_args stores concrete types keyed by `j%len` for dedup + synth_map cuts back to old_code +
  frame slot types take concrete types + reload takes `z_fn_user_param_tys[slot]`. Promoted to
  tests/zfn-generic-anytype-cross.zig (316/316).

### Recently retired (2026-09-12)
- **zcall-generic-anytype-cross / zcall-generic-comptime-cross**: leaf shape (no
  suspension point) correctly rejected per spec 1.1; restructured to the legal shape
  (caller = call-flavor compositor, generic callee = yield-flavor) and promoted to
  tests/zcall-generic-anytype-cross.zig + tests/zcall-generic-comptime-cross.zig
  (Debug + ReleaseFast green). The z_call instantiation path needed no new work
  (covered by the item16 fix).
- **mixed-yield-zcall-defer-cross**: already promoted to tests/ in the batch-22
  migration (stale ledger entry removed).
- **inlinefor-yield-comptime-var-cross**: stale old-arch single-arg `@resume` API
  (`expected 2 arguments, found 1` under zpass); the old RUNFAIL symptom no longer reproduces.
  Adapted to the two-arg `@resume(x, .{})` + state driver and promoted to
  tests/inlinefor-yield-comptime-var-cross.zig (Debug + ReleaseFast green).

### Recently retired (R5)
- **generic-return-T-poison-crash / generic-multi-instance-dedup** (found in R4, rooted out in R5):
  generic `z_fn gen(comptime T, v:T) T` crashed single-instance on `generic_poison` + multi-instance
  `f64=0` dedup. Seven linked root causes: declaration-time poison never re-evaluated + comptime_args
  layout vs dedup key + slot order (slot_tys / store / placeholder / reload) misjudging `comptime`
  value params. Fix (3 Sema sites + 2 PerThread sites): re-evaluate the return type at instantiation +
  comptime_args switches to j order + 4 `is_comptime` checks. Promoted to
  tests/zfn-generic-return-T-cross + zfn-generic-multi-instance-cross.

### Recently retired (R2)
- **bug-zfn-loop-plain-call / bug-task-pool-loop-spawn** (found in R2):
  loops + plain function calls inside z_fn -> Liveness crash. Root cause: the loop-head
  pre-scan ZLoopSuspendScan mistook every `.call` for "has a suspend" -> loop-head refresh
  injected into the loop -> the Liveness loop-body live_set grew without bound. Fix (Sema.zig zirLoop
  callback): the .call branch checks packed_modifier; only .z_call_kw counts.
  Promoted to tests/zfn-loop-plain-call.zig + zfn-loop-spawn-pool.zig + zfn-loop-std-call.zig.

Ledger history (batches V69-V75) lives in git log (mirrored in docs/progress.md).
