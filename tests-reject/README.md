# tests-reject -- expected compile-rejection set (scanned by run-reject.sh)

Each file is a rejection case that fails **by design**: gracefully rejected by a z-extension guard
at compile time (verdict REJECT counts as green), **not a bug**. A compiler crash (panic/assert)
counts as CRASH (zero tolerance).

> Contrast: `tests-bug/` = genuine booked bug exhibits (wrong values/crashes; promote to tests/
> once fixed); `tests/` = positive cases (must carry strict assertions). Triage verdicts live in
> docs/conventions.md §3.

## Annotation convention (upstream zig compile_errors style)

Each file declares its expected rejections as one or more column-0 `// error: <reason>` lines
(the first such line is the file's first comment line by convention; order does not matter and a
case may document several meaningful diagnostics). Free-form follow-up comments may follow
(root-cause derivation, feasibility assessment, alternatives). Each file carries its own
expectation; it never depends on directory-name semantics. Cascades that only appear after error
recovery (e.g. the z_lower pseudo-instruction backstop) are deliberately **not** annotated.

## Current disposition table (the guards of the original arc)

These rows cover the guards that existed when the table was written. The suite has grown past them,
and the newer families state their reason in the file header instead of one row per file (spawn
context hooks, task head and state stores, comptime bans, inferred error sets, argument shapes), so
the table is an index to the earliest guards rather than a listing of the directory: `ls` is the
listing.

### By-design guards (one row per guard, alternatives in per-file comments)

| Case | Rejection reason | Nature |
|---|---|---|
| `rej-spawn-not-zfn.zig` | @spawn targets must be z_fn (plain functions have no frame type, so no Task frame can be synthesized) | semantic guard |
| `rej-zcall-plain-callee.zig` | z_call callee must be a z_fn | semantic guard |
| `rej-task-in-plain-fn.zig` | @task is only usable inside z_fn | semantic guard |
| `rej-yield-in-plain-fn.zig` | @yield is only usable inside z_fn | semantic guard |
| `rej-zcall-in-plain-fn.zig` | z_call is only usable inside z_fn (relaying z_call through plain code is illegal) | semantic guard (dispositioned 2026-09-01, see discussions/2026-09-01-review-tests-coverage.md §1) |
| `rej-call-zfn-plain.zig` | Plain call into z_fn (`call it with 'z_call'`): the baseline shape | calling-convention guard |
| `rej-call-zfn-auto.zig` | Same ban through `@call(.auto, leaf, .{3})` (user arity is correct) | calling-convention guard |
| `rej-call-zfn-hidden-args-auto.zig` / `rej-call-zfn-hidden-args-plain.zig` | Hand-supplied hidden actor params (all four arguments spelled out, so the arity check passes) must still be rejected; the z_fn ban is arity-independent (anti-bypass pin, 2026-09-12) | calling-convention guard |
| `rej-call-zmodifier.zig` | `z_call` written as a call modifier: the unquoted `.z_call` dies in the parser (`expected expression, found '.'`) | syntax guard |
| `rej-call-zmodifier-quoted.zig` | `.@"z_call"` as an @call modifier (quoted spelling reaches Sema): `enum 'builtin.CallModifier' has no member named 'z_call'` | Sema guard |
| `rej-mix-yield-zcall.zig` | z_fn mixes z_call and @yield in one declaration | compositor-shape guard |
| `rej-zcall-arg-extra.zig` / `rej-zcall-arg-missing.zig` | z_call user-arity mismatch (hidden params not counted) | arity guard |
| `rej-zcall-operand-not-call.zig` | z_call's operand shape: a non-call operand. A `.field_access` callee is accepted now (positive coverage: `tests/zcall-method-syntax.zig`), and the gate is syntactic, so binding the callee to a local is the generic workaround | syntax gate |
| `rej-spawn-args-not-tuple.zig` / `rej-spawn-result-type-mismatch.zig` | the two `@spawn` misuse classes: a non-tuple argument operand, and an actor whose declared return type differs from `ZTaskContext.Result` | spawn-site guards |
| `rej-zfn-export.zig` / `rej-zfn-variadic.zig` / `rej-zfn-callconv.zig` | declaration modifiers that conflict with the hidden actor ABI: `export`, variadic parameters, an explicit calling convention (`inline` is pinned separately) | `fnDeclInner` entry guards, triggered by the declaration alone |
| `rej-zcall-in-comptime.zig` | z_call inside comptime blocks | comptime guard |
| `rej-zfn-address.zig` / `rej-zfn-as-fnptr.zig` / `rej-coerce-plain-fn-to-zfn.zig` | Address-of / fn-pointer coercion of z_fn, and the reverse direction: a plain fn assigned to a value whose type is an actor's fn type (both coercion branches sit at Sema.zig:29267-29273) | type-system guard |
| `rej-zfn-empty.zig` | Pseudo-free z_fn (a z_fn body must hold a z element) | shape guard |
| `rej-zfn-inline.zig` / `rej-zfn-no-body.zig` | inline z_fn / body-less z_fn declaration | declaration guard |
| `rej-defer-suspend.zig` / `rej-errdefer-suspend.zig` / `rej-defer-zcall.zig` / `rej-errdefer-zcall.zig` | The two suspending primitives inside a defer/errdefer body: `@yield inside defer or errdefer` and `z_call inside defer or errdefer` (precise location anchors; supersede the retired rej-defer-yield-cross). The gate lives in AstGen (a defer body is analyzed at depth 0 and re-analyzed only at the exit point, so Sema cannot see the shape) | narrow reject by design |
| `rej-zfn-recursive.zig` / `rej-zfn-recursive-indirect.zig` | z_call cycle among z_fns (direct self-call, and a -> b -> c -> a): a synthesized frame embeds the frames of its z_call targets, so any cycle is an infinitely sized recursive type. Sema records the z_call edges and reports `recursive z_fn is not supported` at the call that closes the cycle (2026-09-12; before that the pass declined silently and the user saw only the generic pseudo-instruction backstop). Body of the direct case uses z_call without @yield, otherwise the mix guard would fire first | semantic guard |

### Upstream-owned async remains (0 files): no guard, no case

The retired `rej-async-*` group (removed 2026-09-12) pinned **upstream** behavior, not a
z-extension guard, and four of its six `// error:` annotations did not match the actual first
error (two of them were not rejected for async reasons at all). Evidence that the fork
inherits, rather than deletes, upstream state (audit `docs/sessions/2026-09-11-port-diff-audit.md`:
D=0, and no deleted line in `work/zig-src` mentions async/await/anyframe/frame/suspend):
`async`/`await` have had no keywords upstream since 0.15.0; `suspend {}` parses through
Parse's own `.keyword_suspend` arm (byte-identical to the vendor baseline) into Sema's
`failWithUseOfAsync` stub; `anyframe` is still an upstream primitive type (`primitives.zig`
has no diff) and `@frame`/`@Frame`/`@frameAddress` are still registered in `BuiltinFn.zig`
(zero-deletion diff). z-pass only adds: 2 keywords (`z_fn`/`z_call`) + 6 builtins
(`@spawn`/`@yield`/`@resume`/`@cancel`/`@Task`/`@task`). Do not reintroduce cases here:
upstream parity is not this suite's subject, and guarding a deletion the fork never made
would re-encode the retired out-of-bounds stance.

### Tentative boundaries, all graduated (was 2 items):
NYI backstops, promote on implementation

The 2026-09-12 rows both graduated (`rej-zfn-recursive.zig` carries a dedicated diagnostic now,
and `rej-panic-parity.zig` became the product bug `tests-bug/panic-parity.zig`, later green as
`tests/panic-zfn-noreturn.zig`). The section later reopened for inferred error sets, now also
graduated:

Concrete (non-generic) z_fn with an inferred set graduated 2026-09-28
Generic z_fn with an inferred set graduated 2026-09-28 as well
(`tests/zfn-inferred-errset-comptime-type-cross.zig`,
`tests/zfn-inferred-errset-anytype-cross.zig`,
`tests/zfn-inferred-errset-comptime-errpath-cross.zig`): the runtime instance stays
machine-typed (ActorRet, like an explicit generic) while an analysis-only shadow instance
owns the per-instance set through upstream's native resolution; R registers under both the
runtime-instance key and the shadow key, and the spawn Result agrees by coercion.
Implementation record: the closed inferred-error-set entry in docs/zpass-open-issues.md.

> V83 promotion log: `fail-splititerator-ptr-cross` ->
> tests/splititerator-ptr-cross (validate_const snapshot chains support field_call roots:
> the it.next().? chain root infers its return type via fieldCallRetTy + frame-slot load
> derivation chains are exempted via is_frame_derived); `fail-arena-methodchain-cross` ->
> tests/methodchain-arena-cross (method-chain intermediate promotion: arena.allocator() crosses
> segments as the alloc's obj while ref reload re-references dead old-segment values -> promote
> method-chain intermediate field_call values at scan time).
> V80/V81/V82 promotion log: `fail-comptime-len-array` ->
> tests/comptime-len-array-cross (evaluated through the stock zirLenLazy block_comptime path);
> `fail-union-switch-const-bind` -> tests/union-switch-const-bind
> (switch_block replay + narrow operand guards); `fail-int-ptr-roundtrip` ->
> tests/int-ptr-roundtrip-cross (address-taken special case -- in-frame derived slot addresses
> stay constant cross-segment, so the write-crossing criterion does not apply);
> `fail-packed-field-cross` -> tests/packed-field-snapshot-cross (scan-time resolveFields backfills
> the lazy field-name table + zAirMemReadDirty backfills value-transform descent to prevent silent
> wrong values from broken chains); `fail-alloc-free-cross` -> tests/alloc-free-cross (method-level
> generic instantiation zGenericMethodRetTy: call-site comptime args evaluate ret_ty + declaration-file
> ZIR slicing + try-wrapped cross-segment promotion + pointer-derivation write-guard admission +
> dedicated airArg entry slots); V82 Phase 3 generic-family eradication: `fail-zfn-generic-param` ->
> tests/zfn-generic-param-cross, `fail-zfn-comptime-param` -> tests/zfn-comptime-param-cross
> (instantiate at spawn: comptime args evaluate and freeze -> getFuncInstanceZFn (a z_fn M1 ABI
> variant) -> full instance-frame synthesis sequence -> @resume re-enters through the instance func;
> comptime params are already frozen and need no re-supply). V82-3d: `fail-generic-method-const-bind` ->
> tests/generic-method-const-bind-cross (fieldCallRetTy obj inference extracts zFieldCallObjTy with
> recursive ref support; make_ptr_const block_comptime-typed refs pass the B3 execution gate;
> zirStructMethodRetTy ret_ty body cuts the instance namespace for closure_get captures).
> `fail-anon-struct-field-read-cross` -> tests/anon-struct-field-read-cross (anonymous-struct field
> snapshot reads cross-suspend resolve the declaration-time type, so the value enters a promotion slot).
> For the early boundaries (arena-methodchain / splititerator-ptr / int-ptr-roundtrip /
> comptime-len-array / alloc-free), see each file's header for its disposition notes.

## History ledger

- Early probe-phase negative cases (z_call inside plain fn and friends) are already folded into the
  dispositions above or promoted (the `zcall-*` / `method-call-*` families); see git log and the
  per-stage records in docs/progress.md.
- Since V68, the "graceful rejection" discipline is uniform: any new rejection path must first
  guarantee no crash (zero tolerance) before message quality is even discussed.

## Submission discipline

New negative cases: must carry `// error:` annotation line(s) + follow-up comments explaining the root
cause; run `./work/run-reject.sh` to confirm the rejection is graceful (REJECT, never CRASH), then
land with the closeout commit.

`./work/run-reject.sh` also runs `./work/tools/check-reject-annotations.sh` automatically against the
transcript it just produced, so the suite is red when an annotation no longer matches the compiler
output (it costs nothing: only logs already on disk are parsed). The check stays quiet on success:
its only default line is `annotation check: OK  cases=... mismatch=0 ...`, so the matrix summary
printed just above it stays visible in a `tail`. Each `// error:` line must be produced by a *distinct* log error
line (one log line can never satisfy two annotations), order is irrelevant, and uncovered log errors
are reported as a count (per-case lines and the uncovered list need `-v`) without failing the check,
since cascades are expected. The matrix itself only prints the first error line plus a
`[+N more error line(s)]` suffix, so this check is what keeps annotations from drifting (wording
changes, argument counts, subjects that another check now preempts).
