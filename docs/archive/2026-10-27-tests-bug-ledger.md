> Archived 2026-10-27 from `tests-bug/README.md`: the inbox has been empty since 2026-10-16. The live README is now a short inbox note; this file preserves the resolved-bug ledger. New bookings: see `docs/conventions.md` §3.

# tests-bug -- triage inbox (sorted in 2026-09-12)

Source: every non-PASS case moved out of tests/ (tests/ now holds only greens).
tests-reject/ = by-design guards; tests/ = green; this directory = everything awaiting
disposition. Follow-up topic: work each group below and either fix the compiler,
pin the guard to tests-reject/, or repair the test.

## 2026-10-15 booking: R3-06 shared station argument (graduated same day)

Found by the `z_lower.zig` Part 19 close read (see `docs/review-report.md` R3-06/R3-07).
`relinkSiteArgs` relinked every station's plan-copy arguments with the load placed for one
station, so when a single cross-suspend value was passed to two `z_call` sites, one site's setup
store read a load that did not dominate it. The original bookings were
`zcall-shared-arg-two-sites-seq.zig` (CRASH: the flat emitter committed, then LLVM aborted with
`Instruction does not dominate all uses!` / `Broken module found`) and
`zcall-shared-arg-two-sites-arms.zig` (REJECT `emit_shape`, last decline `emit-verify-dominance`).

Fixed and graduated to tests/: the sequential form is `tests/zcall-shared-arg-two-sites.zig`, the
cond_br-arm form is `tests/zcall-shared-arg-branch-arms.zig`, and the spill road is
`tests/zcall-shared-spill-arg-two-sites.zig`. The same change taught the verifier's block graph
the entry dispatch's case edges (R3-07): with the relink bug still in place the sequential form now
declines inside the pass (`emit-verify-dominance`) instead of reaching LLVM.

## Current status (2026-10-16): **0 files on the books**

The directory holds only this README. The last bookings (the shared-station-argument pair in the
`## 2026-10-15 booking` section above) graduated the day they were opened, and G3, the last group
without a closure line, is closed below; no case here is waiting on a disposition.
`./work/run-bug.sh` runs an empty pool; what remains is the triage record and the per-group
dispositions.

### The G1 group is closed (2026-09-14)

The one-primitive rule (`zpass-final.md:53`) stands: the user kept the ban and repaired the inherited
specimens instead, because these cases predate the zpass spec (first entry 2026-08-15 through
2026-09-03) and the conflict was between the old assets and the new rule. Every mixed body took the
spec's own rewrite -- the bare suspension moves into a `yield_leaf` and is called with `z_call` --
and the suspension count is unchanged (z_call only connects; the leaf owns the parking), so no
assertion had to move. 32 of the 62 graduated to `tests/`; the remaining 30 are now ordinary shape
or metadata entries below instead of a design boundary. Mixed bodies left in this directory: **0**.
See `docs/sessions/2026-09-14-d1-mix-migration.md` and `docs/discussions/2026-09-14-d1-mixing-route.md`.

Measured by first error on 2026-09-14, after the migration (31 = 30 reject + 1 runfail):
G3 pseudo-instruction NYI **29** (27 z_call, 2 z_yield), G5/must-contain **1** (`zfn-loop-spawn-pool`),
G6 runfail **1** (`cancel-defer-unwind`).

> 2026-09-16 night: `labeled-block-break-zcall` **graduated** (it had been running clean; the
> shape is a labeled block whose break carries a station result). Pool = **3**: the two G5
> spawn-flavor blockers below and the G6 case. The tally lines above are stale in places
> (`G3 pseudo-instruction NYI 29` belongs to the era before the flat emitter took the
> pseudo-instruction family); the per-case sections further down are current.

> 2026-09-17 evening: `cancel-defer-unwind` **graduated** (G6 closed, pool = **0**). A `z_call`
> site's done road now checks the task's cancel flag before its own tail runs, and a cancel runs
> the plain defers live at that site before the task retires to `.canceled`. AstGen records the
> defer chain at the site, Sema analyzes it once into a side block and stores the members as an
> `air_extra` slice, and the lowering tables that slice as a body -- so the plan labels it and the
> order walk orders it like any other body. That last step is what places a cross-suspend read of
> the station result *inside* the drain, ahead of the instruction that reads it. See
> `docs/sessions/2026-09-17-cancel-drain-landing.md`.

The shape matrix (`docs/discussions/2026-09-14-shape-matrix-baseline.md`) added one entry:
`leaf-aggregate-result-yield`. It is the same station template as a passing case (`tail-return`) with
one difference -- the leaf's result type -- so the blocker is the leaf-side lowering, not the
container. The matrix lists the affected profiles (array, struct and tagged union reject; slice,
pointer and vector pass) and the two unbooked container shapes it found (`if-both-arms-return`,
`if-expr`); the other void cells stay as clean rejects recorded there.

`leaf-aggregate-result-yield` graduated 2026-09-15 (the file left this inbox for `tests/`): the flat
emitter now frames every local and reloads cross-suspend values at the station continuation, so
the leaf's `ret_ptr`/`ret_load` composite result lowers. Inbox 31→30, tests 423→424.

The constant-fallback catch-join shape graduated 2026-09-14 (5 cases: `zfn-const-catch`,
`zfn-catch-var`, `zfn-catch-cross-unwrap`, `inferred-catch-cross-suspend`, `net-epoll-errors`);
the remaining catch-family cases need a switch fallback, an in-arm second catch, or are
non-catch error-union shapes.

The return-dispatch tail graduated 2026-09-14 (2 cases: `zfn-erru-nested`, plus the
minimal single-station `zfn-erru-dispatch-min` kept as a regression): Sema lowers
`return <dynamic error union>` to a bare cond over is_non_err with a ret on both arms;
the arms converge into a join block and the terminal delivery stores the value.
See `docs/sessions/2026-09-14-d1-mix-migration.md` §11.

The `net-epoll-*` hygiene issue is closed: `basic` and `fanout` pass and graduated to tests/, and
`errors` now reports its real blocker (the catch family). They had failed as `unable to load
'epoll.zig'` because the reorg never carried `tests/lib/` along, and a sibling-directory import
cannot fix that -- Zig rejects an import that escapes the module root, and compiling
`tests-bug/x.zig` makes `tests-bug/` that root. A `lib -> ../tests/lib` symlink keeps one source
and satisfies the (lexical) nesting check; it can go once the last user graduates.

`net-retry` graduated 2026-09-16 (the station result type gate): spec 1.2 puts **no Result gate
on a z_call callee** -- only a `@spawn` target has its return compared -- yet both lowering paths
demanded that the child's result type equal the caller's, so a legal retry shape (`req` returns
`anyerror!u32`, `client` returns `u32`) was rejected by the old path and by the flat path's
plan-time gate. The flat emitter now checks the destination type at each direct-write site and
otherwise delivers through a slot typed by the child's own result, which retired the gate: the
case compiles, runs and reports `done == 42` with two requests. Inbox 30→29, tests 424→426 (with
`zcall-child-result-type-free.zig` pinning the rule from spec 1.2 directly).

Eight G3 cases graduated 2026-09-16 (the shared child slot): `block-mixed-suspends`,
`block-multi-zcall-result`, `branch-promote-both`, `branch-promote-else-yield`, `fmt-allocprint-cross`,
`string-slice-cross`, `zcall-as-if-cond` and `zcall-switch-promote` each mix a value-returning child
with `yield_leaf`, so the flat emitter's demand for a single child type held all eight. It now sizes
one slot for the largest child frame and every station bitcasts its own frame pointer from it -- the
same sizing the shape-driven pass already applied -- so the eight compile and run to their
assertions (`branch-promote-both` prints 10 and 20, and the value checks in all eight are live).
The catch-fallback probe graduated the same way. Inbox 29→21, tests 426→435. G3 is 18 now (17
`z_call`, 1 `z_yield`), all of them the pseudo-instruction-leak family waiting on the flat emitter's tag
coverage; G5/must-contain keeps `zfn-loop-spawn-pool` and G6 keeps `cancel-defer-unwind`.

The station-argument slice graduated ten cases at once (2026-09-16 afternoon):
`control-for-array-suspend`, `control-loop-continue-label`, `control-while-opt-iter`,
`multi-task-loop-zcall`, `opt-if-capture-orelse`, `stress-bigframe-manylocals`,
`stress-loop-zcall`, `stress-mix-everything`, `zcall-in-loop`, `zfn-print-multi`. They all drive a
`z_call` whose argument is not a formal parameter -- a loop capture, an if-capture, an accumulator
-- which is the shape the flat emitter had no way to carry across the continuation label, so both
paths declined and the pseudo-instruction leaked. Every one of them asserts a real value (`done != 20`, the
three-way `ea/eb/ec` sums, `ra=rb=465`, ...), and none of those values had ever been observed before
this slice: a green run here is runtime evidence, not just an admission change. Inbox 20->10.

The unreachable-tail slice graduated four more (2026-09-16 evening): `catch-errswitch-cross`,
`slice-fill-cross-suspend`, `taggedunion-local-cross`, `zcall-switch-enum-payload`. Each body ends
in a terminal the flat emitter had refused to lay down (`unreach` after an arm that returns, the
tail of a loop that cannot fall through), so the whole function fell back and the pseudo-instruction leaked.
Inbox 10->6; the four left are `arraylist-local-cross`, `nested-spawn-two-level` and the two
registered keepers (`zfn-loop-spawn-pool`, G5; `cancel-defer-unwind`, G6).

The vector slice graduated one more (2026-09-16 night): `vector-shuffle-splat` (item 23). The ref
walker now answers for `shuffle_one` / `shuffle_two`, whose mask is a u32 table and whose runtime
operands follow it, and the frame slot pointers no longer claim the pointee alignment: the frame
arrives as the byte slice `spawn_alloc` returned, so a `@Vector` slot was reached with aligned moves
and faulted on the first shuffle. Unaligned slot pointers fix the vector case and the latent
over-claim for every other slot type at the same time.

The `try` slice graduated one more (2026-09-16 late): `arraylist-local-cross`. Air defines a try
as a payload value plus an error road that always returns, and the backend used to lay that road
down itself with a plain AIR `ret`, which the actor ABI has to rewrite; the flat emitter now takes
the instruction apart (a flag and a payload read, with every consumer re-pointed) and emits the
error road as a body of its own. The case's assertions are live value checks (the appends carry
10 and 30 across the suspends, so the sum is 42), so its green run is runtime evidence that the
error road and the payload both survive a park. Inbox 6->5.

`cancel-in-loop` graduated 2026-09-16 (the `@task()` rewrite): the flat path now rewrites the
pseudo-instruction into the hidden task parameter, so this case compiles where it used to be rejected. Its
assertion was stale rather than its behavior: it read `state.done` after a cancel, which names an
inactive union field, and Debug panics on that. Spec 5.5.4 makes the station's done road check the
cancel flag and cut the rest of the body, so the finale is the terminal `.canceled` state and the
value the body would have returned is discarded -- the same defect class as `zfn-erru-cancel`, and
the repaired assertion says exactly that (the shape, `@task().canceling` behind a loop-carried
`z_call`, is unchanged). Inbox 21→20, tests 435→436.

No forward case depends on the inferred-error-set limitation any more: `control-if-else-chain`
carried it incidentally (its subject is an if-else chain), so the inferred set is spelt out as the
empty `error{}!u8` and the case graduated to tests/.

The three `@spawn target must return Result` specimens are gone: two graduated and one joined
the pseudo-instruction queue. That group was a case-code defect class, not a lowering gap -- a target whose
return type did not equal the unit's root type can never compile, and `work/tools/check-spawn-meta.py`
now lints for it (see `docs/sessions/2026-09-14-d1-mix-migration.md` §6, which also records the
sibling it found in `zfn-loop-spawn-pool` and the one case left for a ruling).

A shadowed const crossed a suspend: `shadowed-const-cross` declared `const v = n` before a
straight-line scope block, read it inside the block (`const v_in = v + 1`) and again after it
(`const w = v + 10`), then returned the second value. Two gates had to open. First, the tail return
had to admit a value computed after the first suspend (the station setup-argument limit required
every other user of an immediate-predecessor value to sit in the same segment; the segment
dominance gate already spilled exactly that use, so the limit only had to admit the return).
Second, opening that gate exposed a latent emission-order bug: pass2 pins a dbg decoration whose
operand is a `.arg` at the top of the body, but the params-take-frame rewrite swaps that operand to
a load appended to the prologue, so the decoration ended up before its own definition and
`checkLowered` rolled the whole function back. The dbg family is now emitted after the prologue and
the rewrite blocks, before the segment bodies. The case graduated to
`tests/shadowed-const-cross.zig`; G3 is therefore 13, and `tests/cross-segment-tail-value.zig` pins
the first gate on its own.

A canceled error-union actor left this inbox: `zfn-erru-cancel` asserted on `state.done` while the
spec (zpass-final.md, terminal states) makes `.canceled` and `.done` exclusive, so it read an
inactive union field -- undefined 0xAA in Debug (wrong error) and incidentally satisfied in
ReleaseFast. It now asserts the state and lives in `tests/`. G3 is therefore 14.

Three value-shape cases left this inbox: the leaf narrow gate used to admit only scalars, so a
`?*u32`, a nested `??*u32` and an array of unions defined before a suspend and used after it
degraded the whole leaf into pseudo-instruction leakage. The gate (and its isomorphic edge classifier)
admits aggregates now, and the three cases plus two new struct/vector nails are in `tests/`.

2026-09-12 graduation: `zcall-nested-3depth` moved to `tests/` once computed z_call
arguments became expressible, followed by `zcall-post-early-ret-cross` once early-return
predicate chains counted as segment-flow members, `inlinefor-zcall` once straight-line
scope blocks are spliced into the surrounding flow, `net-timeout-cancel` once pure flow
containers pass through verbatim (the latter also aligned its round-count expectation with
the cancel = canceling + resume semantics, spec 5.5) and `task-pointer` once z_task defs
travel the flow as ordinary members; see `docs/zpass-open-issues.md` item 19.
Same day intake: `cancel-defer-unwind` moved in from the retired probe directory once it
was judged a product bug (G6 below) rather than a probe pin, and `panic-parity` moved in from
tests-reject/ once the least-surprise rule made it a product bug as well (a rejected `@panic`
tail is not a by-design guard). That second booking closed the same night: the shape is
admitted now and the case graduated to `tests/panic-zfn-noreturn.zig` (see Recently retired).

## Groups (by first-error symptom)

### G1 mix -- **closed 2026-09-14** (was 62: 32 graduated, 30 became shape/metadata entries)

The former headliner; see the status block above for the disposition. The rule itself is unchanged,
and the group is empty now, so it is kept only as the record of where these cases came from.
arraylist-local-cross bitops-u64-cross block-mixed-suspends block-multi-zcall-result
branch-promote-both branch-promote-else-yield cancel-nested cast-coerce-cross
catch-errswitch-cross control-for-array-suspend control-if-else-chain defer-zcall-result
err-chain-try-3depth erru-chain-nested float-math-cross fmt-allocprint-cross
inferred-catch-cross-suspend inferred-zcall-cross-suspend large-error-union-cross
locals-bind-yield locals-cross-yield locals-mixed locals-var method-receiver-cross-suspend
mixed-yield-zcall-defer-cross multi-comptime-param-cross nested-5level-yield-cross
net-accept-loop net-epoll-basic net-epoll-errors net-epoll-fanout net-fan-in params-side-effect
plain-call-generic-anytype-cross promote-nested-depth ptr-param-through-zcall slice-fill-cross-suspend
stress-bigframe-manylocals stress-deep-chain stress-loop-zcall stress-mix-everything stress-promote-chain
stress-promote-many stress-yield-zcall-mix-cross string-slice-cross
structarray-elem-cross zcall-as-if-cond zcall-chain-result zcall-in-loop zcall-seq-order
zcall-switch-promote zcall-two-in-expr zcall-void-result zfn-catch-cross-unwrap zfn-catch-var
zfn-comptime-type-zcall-cross zfn-const-catch zfn-erru-nested zfn-generic-nested-outer-cross
zfn-print-multi zfn-try-call zfn-try-two-call

### G3 pseudo-instruction NYI -- **closed 2026-10-16** (was 35): `TODO (LLVM): z_* pseudo-instruction reached codegen`
A lowering pass declines the body, so the codegen backstop fires on the leftover pseudo-instruction.
Counted by first error (the rule this heading states); the tally grew from 11 to 34 on 2026-09-14 because the
G1 repair converted mixed bodies into conventional shapes -- exactly the intended outcome (a design
boundary turned into a shape queue, see the status block):
- z_call (34): arraylist-local-cross bitops-u64-cross block-mixed-suspends block-multi-zcall-result
  branch-promote-both branch-promote-else-yield cancel-in-loop catch-errswitch-cross
  control-for-array-suspend control-loop-continue-label control-while-opt-iter fmt-allocprint-cross
  inferred-catch-cross-suspend labeled-block-break-zcall multi-task-loop-zcall nested-spawn-two-level
  net-retry opt-if-capture-orelse slice-fill-cross-suspend stress-bigframe-manylocals stress-loop-zcall
  stress-mix-everything string-slice-cross structarray-elem-cross taggedunion-local-cross
  zcall-as-if-cond zcall-in-loop zcall-switch-enum-payload zcall-switch-promote zfn-catch-cross-unwrap
  zfn-catch-var zfn-const-catch zfn-erru-nested zfn-print-multi
- z_yield (1): (none - `vector-shuffle-splat` graduated 2026-09-16 night, item 23)

`nested-spawn-two-level` root-causes in G5 (the drive layer cannot drive a z_fn child) and only
shows this symptom first.

The optional/union rows above (and any future "only scalars may cross a suspend" row) are **NYI**, not a
design boundary: the project goal is that a plain `fn` becomes a `z_fn` by adding `@yield`/`z_call` and then
compiles and runs correctly (least-surprise). They were queued work, not open decisions (the ledger's
`非标量值跨挂起` section carries their disposition).

Closed 2026-10-16: every name in this group is a `tests/` case now -- checked name by name against all
four directories (34/34 z_call names present in `tests/`, none left here, in `tests-reject/`, or in
`tests-probe/`), and the `z_yield` row's `vector-shuffle-splat` graduated 2026-09-16. The list stays as
the record of the era when the codegen backstop carried these shapes.

### G5 spawn-flavor blockers (0): both cases now have a lowering path

`zfn-loop-spawn-pool` **graduated 2026-09-17** (P2 of the overnight bug clear), together with the
rule it needed. Its actor spawns a leaf per loop iteration and drives it with `@resume`, so the body
holds neither a `z_call` nor an `@yield` of its own and the must-contain classification in AstGen
rejected it before any lowering could look at it. That gate now counts `@spawn` as a qualifying
construct (`z_fn must contain @yield, z_call or @spawn`), on the ruling that an actor which only
dispatches work is legitimate. Two lowering-side blockers surfaced behind it and both are fixed: the
flat emitter declined a body with no station and no yield even though a z_fn body is an actor
whatever it holds (its prologue and done-tail are required either way), and the pseudo-instruction search that
feeds the drive expansion stopped at nesting depth 8 while the emitter's own walker admits 64, so a
`@resume` nine containers deep was never visited and read as "no lowering path claimed this shape".
Its assertion is a live value check (the four driven leaves contribute 10, 20, 30 and 40), so the
green run is runtime evidence of the whole drive path, not a compile-only pass.

`nested-spawn-two-level` **graduated 2026-09-17** (P1 of the overnight bug clear). It never needed a
new mechanism, only a claim: `zLowerFnBody` routed a z_fn body with a yield into the leaf arm and
one with a z_call into the compositor arm, and both arms required a zero spawn count, so a body that
spawns -- `@spawn` plus a `@resume` drive loop plus a `z_call` to the same callee -- matched no arm
and its pseudo-instructions reached codegen. The pass now has a third arm for actor bodies carrying
`z_spawn`/`z_resume`/`z_cancel`: it runs the same `expandDrive` and `expandSpawn` synthesizers the
plain function arm uses, then hands the pseudo-free body to the flat emitter, which lays it down
with its frame and dispatch. The spawn expansion stores the child's actor address in the task head,
so the drive reads it back from there and is indifferent to the kind of body the spawn sat in; the
case exercises both roles of `leaf` (spawned root actor and `z_call` callee) and its assertion reads
the driven result (`ok p01: 111`), so the green run is runtime evidence, not a compile-only pass.
The arm is snapshot-guarded like the other two: a decline restores the state at the gate and leaves
one pseudo-instruction for codegen, so an unclaimed shape still reports instead of emitting wrong code.
`zfn-loop-spawn-pool` joined on 2026-09-13 (was G2, where a pseudo-free helper hid the real
blocker): it spawns in a loop and aggregates, so it needs the same drive-layer support. Its first
error is the must-contain gate, which is why the G1/G3 tally does not see it. `nested-spawn-two-level`
-- leaf is exercised in both roles (spawned by mid as a root actor with R = !u32, and z_call'ed by
mid as a non-root callee). The Result gate is satisfied; what remains is structural: no pass
claims a z_fn body containing @spawn (leaf gate bans spawn, compositor demands z_call, drive gate
demands a plain fn), and a `try` on the z_call result adds the post-station-control-flow family on
top. Drive-layer spawn-in-zfn is the missing piece; the case currently stops at the z_call pseudo-instruction
first, so it also appears in G3.

> `@spawn` inside a plain fn is green (`tests/spawn-oom-handling.zig`); the gap is
> specifically the z_fn compositor driving a child task.

> 2026-09-12: the other four G5 cases graduated. Each was a mismatched-R sibling whose
> unit admits one root type; splits and call-flavor roots restored full coverage:
> `ptr-param-family-cross` + `list-ptr-container-cross` (error-union half),
> `slice-opt-cross-suspend` (u8 half via root), `zfn-anytype-two-params-cross`
> (f64/i32 instances via root; f64 path forced the `float_from_int` segment admission),
> `zfn-generic-two-types-cross` (u16 half via root).

> Re-probe tool: `bash work/run-bug.sh [kw]` (replicates the run-probe four states over this directory).
> 2026-09-03 progress: 2 CRASHes (errunion generics) fixed by V84 and promoted; cancel-comptime-cond
> and stress turned out to be **wrong test assertions** (behavior was correct; fixed the assertions
> and promoted); superseded by the 113-case triage inbox above.

### G6 cancel x defer interaction -- **closed 2026-09-17** (was 1, now 0)
cancel-defer-unwind (graduated to `tests/cancel-defer-unwind.zig`) -- the cancel unwind must still run
the defers registered before the station (spec 5.5.4); the guard-lit DONE road cut the tail and
skipped the user defer chain, a real leak (fd/memory defers never fire). Attributed in item 17; the
fix needed a drain path that item 18 blocked. Verdict was runfail on `DeferD1Skipped` (d1 runs
exactly once, d2 was never registered so it must not run, terminal state `.canceled`).

> 2026-09-17 evening: **closed**. The done road now checks the cancel flag first and, on cancel,
runs the defers live at that site before retiring to `.canceled`. Item 18 turned out to be a
`Data`/`FieldEnum` table desynchronisation, fixed by the lockstep assertion, so the drain route it
was blocking became available. See the entry under Recently retired for the five obstacles the
activation turned up.

> 2026-09-17: **last case in the pool**, and now located exactly. The AIR of `worker` shows the
> cancel road as `z_condbr(canceling, t=done, f=continue)` -- it jumps to the retirement label and
> so skips the whole continuation, which is where both defer bodies sit (the `return` expression is
> evaluated before them, which is why they cannot be recognised as a suffix). The terminal state is
> already right: the drive layer sets `.canceled` in `main`. So the only missing piece is running the
> defer chain entered before the station. The frontend route (drain pseudo-instructions around each
> defer body) is the sound one; the WIP design on `origin/wip-drain-*` predates the flat emitter and
> would have to be redone against it. Reconnaissance on item 18 surfaced one concrete hazard:
> `Zcu.loadZirCacheBody` rebuilds a `safety_tag` union by indexing `Zir.Inst.Tag.data_tags` with the
> tag value, so any serialized ZIR read across a change in tag numbering yields a valid tag with a
> garbage payload -- the exact reported symptom. Whether the mainline crash took that path is not
> proven, since this fork's `Zcu` only holds the two cache directories. Next step: apply the tags,
> clear every Zig cache, and re-run.

### Recently retired
- **cancel-defer-unwind -> tests/cancel-defer-unwind.zig** (2026-09-17, G6 closed, pool empty): the
  case that had kept the pool non-empty since 2026-09-12. The done road cut the tail without running
  the defers the task had entered, which violated spec 5.5.4 for every scope-owning defer (fd,
  allocation). The drain is now recorded at the `z_call` site by AstGen, analyzed once by Sema into a
  side block, stored as an `air_extra` slice, and laid down on the cancel arm by the flat emitter.
  The obstacles worth remembering: an AstGen sub-block shares its caller's instruction buffer, so a
  pseudo-instruction added through it never enters the analyzed body; an analyzed body ends only on a
  terminator;
  that terminator makes the walk report `ComptimeBreak`, which the defer case already catches; the
  recorded AIR must be the side block's member list, not an AIR table span, because a defer body
  holding an inline block registers that block's body in a list of its own; and a drain is a body, so
  it must go through `emitBody` rather than raw appends, or the load replacing a station result lands
  after its use. All five are in `docs/sessions/2026-09-17-cancel-drain-landing.md`.
- **bitops-u64-cross, structarray-elem-cross -> tests/** (2026-09-14, the expression-position family, first slice):
  both were the same wall - a pure derivation reached after the stations that the segment admission did not list, so
  the scan stopped on it (`popcount`, `struct_field_val`, `ptr_elem_ptr`). The fix is a pure-derivation group in
  `compRematOk` (bit introspection, aggregate/slice/pointer element and field derivations, pointer predicates); the
  variants already admitted elsewhere (`loopArmDataOk` holds the element-value projections, `earlyRetPure` holds the
  field-pointer family) are why the addition reads as one family rather than case-driven names. Every entry must be a
  deterministic function of its operands, so a replayed segment yields the identical value. Two sibling cases in the
  same group get no further by this: `arraylist-local-cross` now stops on `block{loop}` (the loop-with-station
  family) and `stress-bigframe-manylocals` on the nested pure block of an `&&` chain (nested-container family).
  The G3 tally drops from 29 to 27 (`z_call`).
- **branch-promote-if-else -> tests/branch-promote-if-else.zig** (2026-09-14, was the load-tail arm): both arms store
  the station result into one promoted local and the tail returns a load of it. Admission (D-1b) was already complete;
  the single remaining wall was the pure-shape partition gate demanding line numbers only in the pre-segment, which
  rejected the slot's constant initializer store. One build settled it: the prime suspect (tail misalignment) printed
  nothing and was cleared, while a member+tag tracer named the real gate (`decline step=pre-seg member=7`). The fix admits
  a constant store into the admitted delivery slot there: the whitelist already proves the slot write-only, the var-framing
  rewrite swaps its dest to the frame slot, and the pre-segment emits verbatim once on first entry. The z_call tally
  drops from 13 to 12 (G3 18 to 17).
- **zcall-in-if-return -> tests/zcall-in-if-return.zig** (2026-09-13, was the arm path): the cond-arm path
  delivered the function result from a single constant and dropped the arm tail, so it only covered shapes
  where the container picks which station runs and the result is a constant. Admission now takes a
  station-less arm (decoration plus one branch out of the container), a non-void child (with the child
  result type equal to the result type), and an arm tail of decorations ending in a ret whose operand is
  the pseudo-instruction itself. Delivery arms hand the child the function result location and skip the
  constant store; the station-less arm gets a synthesised section that writes the tail constant and
  leaves through DONE, the same exit every other arm road takes. Two traps worth remembering: Zig rejects
  `if (opt) |v| if (cond) { ... }` (the outer body cannot be an if statement without an else), and
  `appendWrapOptional` returns an instruction index, not a ref. The G3 tally drops from 13 to 12.
- **errdefer-cancel-cross -> tests/errdefer-cancel-cross.zig** (2026-09-13, was T3): nested early-return
  containers, slice one of two. A `.@"try"` whose body is the error road and ends in a ret is admitted
  verbatim as a flow member, so the try value keeps a single definition; the delivery is fixed up at
  emission by rewriting the nested ret into a result store plus a jump to DONE. The container cannot ride
  `earlyRetOf`'s expansion, which replaces the container and drops the else-arm operand. Two traps worth
  remembering: `borrowBody` takes the body *start* offset, and `segFlowHolds` has to count container body
  members as members of the segment the container sits in (otherwise the pseudo-instruction use-point
  gate rejects).
  The bare tail `switch_br` half (`taggedunion-local-cross`) is still open.
- **shadowed-const-cross -> tests/shadowed-const-cross.zig** (2026-09-13, was G3): two gates, one
  latent bug. The tail-return gate now admits a cross-segment value (the spill registration that
  serves it already existed), and the dbg family is emitted after the prologue/rewrite blocks instead
  of at the top of the body, because pass2 pins `.arg`-sourced decorations there while the
  params-take-frame rewrite turns that operand into a prologue load (`zassert: dangling operand ref`
  was the symptom). The minimal reproduction of the second gate is a named parameter binding before
  the suspend (`const v = n`) whose value is also read after it.
- **stress-100-tasks -> tests/stress-100-tasks.zig & task-alloc-count -> tests/task-alloc-count.zig**
  (2026-09-13, was G3 z_resume): the driver resolved the actor by walking the spawn chain from the resume
  operand, so a task pointer that travelled through a runtime container (an array element, a loop
  variable) lost the chain and the whole function silently kept its pseudo-instructions. The
  actor identity now rides in the task head (`Task.entry`, the decision recorded in
  `docs/zpass-final.md` section 3) and the drive calls through it, deriving frame offset, state
  union and result payload from the task type alone;
  a minimal nail (`tests/resume-task-in-array.zig`) pins the container shape.
- **cancel-basic -> tests/cancel-basic.zig** (2026-09-13, was G3): not a walker gap at all. The leaf
  rewrote `z_task` into `bitcast(task_arg)` while scanning only the top-level body, but
  `@task().canceling` keeps its z_task inside the if-arm's block -- the leaf reported `plant-ok`,
  then `checkLowered` saw the leftover pseudo-instruction and rolled everything back. Rewriting now uses the
  recursive body walker, and the case's final state assertion was aligned to the runtime's
  terminal `.canceled` (spec 5.5; the returned value is discarded by design).
- **asm-cross -> tests/asm-cross.zig** (2026-09-13, was G3): same walker gap as the atomic store --
  `.assembly` keeps its Ref operands in the extra record (output pointers, then input values), which
  the walker did not read, so it abstained and the leaf scan declined the body. The walker now walks
  that Ref table, which also lets the var-framing rewrite reach the asm's operands.
- **atomic-store-cross -> tests/atomic-store-cross.zig** (2026-09-13, was G3): the first z_yield case
  to graduate. `RefWalker.visit` knew `.store`/`.store_safe` as bin stores but not the four
  `.atomic_store_*` tags, which Sema emits through the same `addBinOp` path; the walker abstained
  (`ok = false`) and the leaf's crossing scan reads that as a decline, so the whole body kept its
  pseudo-instruction and only the codegen backstop fired.
- **G2 must-contain (24 files, group closed 2026-09-13)**: the whole group was spec-1.1 bookkeeping
  rather than compiler bugs -- a z_fn with no `z_call`/`@yield` is rejected by AstGen's lexical scan
  by design ("no suspend point, no meaning"), so these were pre-spec probes. Disposition: seven
  repaired into green cases (`basic-done`, `basic-return`, `const-deref-binding` -- the V75
  const-binding bug is gone and a deref bound to a const now works across a suspend --
  `nested-3level-nosusp`, `spin-handshake-poll`, `zfn-loop-plain-call`, `zfn-loop-std-call`), eight
  deleted (near-duplicates of a kept sibling, or isolation probes for the fixed nested-generic
  ArrayList bug whose full path is green in `tests/nested-generic-cross.zig`), eight reclassified to
  G1 (repairing the pseudo-free helper exposed that they mix both primitives), one to G5
  (`zfn-loop-spawn-pool`).
- **G4 IES (3)** (2026-09-13): `zfn-errunion-anytype-cross`, `zfn-errunion-comptime-type-cross`
  and `zfn-fs-write` were never product bugs -- an inferred error set on a z_fn is a booked
  limitation with a spelling workaround, so they moved to tests-reject/ as tentative NYI pins
  (`rej-zfn-inferred-errset-anytype-cross.zig`, `rej-zfn-inferred-errset-comptime-type-cross.zig`,
  `rej-zfn-inferred-errset-fs-write.zig` -- the blocker leads the name and the variant follows,
  so the filename alone says what is rejected; see that suite's README and
  docs/zpass-open-issues.md item 21). The
  capabilities behind them are covered green: `tests/zfn-fs-write.zig` runs real file I/O inside
  a z_fn with an explicit `anyerror!void` return type.
- **panic-parity -> tests/panic-zfn-noreturn.zig** (2026-09-13, was G7): a `z_fn` whose tail
  is `@panic` / `unreachable` / `@trap` ends in `.unreach` instead of `ret`. Fixed in two
  places: the leaf shape gate now admits a divergent tail (`.unreach` / `.trap` as the body's
  last tag; the body middle stays rejected, since a divergent instruction there would silently
  skip the members behind it), and the LLVM backend must not drop same-body followers of a
  divergent terminator (`.unreach` / `.trap` used to `return` from `genBody`, leaving the
  unified exit tail's `z_label` blocks without terminators -- the module-level "Basic Block ...
  does not have terminator" error that the booking started from). The caller then recovers by
  itself: the leaf no longer declines, so its frame keys stay registered and `expandSpawnOne`
  succeeds for the `@spawn` that was previously stranded. Graduation criterion: an in-process
  panic handler (`std.debug.FullPanic`) instead of a child exit-code comparison -- the harness
  judges a case by exit status and an aborting process is indistinguishable from any other run
  failure, so the handler exits 0 only when the panic arrives from the resumed task with the
  expected message and distinct nonzero statuses for every other outcome.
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

Shared helper imports: this directory used to carry a `lib` symlink to `../tests/lib` so a case could
`@import("lib/...")` the way the cases under `tests/` do. It was removed on 2026-09-18 while the pool
was empty, since nothing here imported it and an unused symlink is a stale promise. A case that needs
it again recreates it with `ln -s ../tests/lib tests-bug/lib`; note that no suite script does this,
so the import fails until it exists.
