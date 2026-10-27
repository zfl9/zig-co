# z-pass policy: reject channels + return conventions

> Closes audit #6 (reject-cause table) and #18 (return conventions).
> Counts below are re-measured on `work/zig-src/src/z_lower.zig` (2026-09-22,
> after the flat-emitter closeout: the `.rejected` survey-union channel and the `todo`
> gap channel are both retired, the last 5 `unreachable` sites are converted to
> `gateFail`); the rules are normative for new code in this pass.
> Companion: `archive/2026-09-10-marker-lifecycle.md` - the plant-pipeline era's
> pseudo-instruction state machine + troubleshooting; the record keeps that era's naming
> because a frozen snapshot quotes the code as it was.

## Reject channels: which mechanism when

| Mechanism | Count | Meaning | Phase |
|---|---|---|---|
| `return false` | 171 | Routine shape mismatch: this input is not admitted. No mutation (rollbackable); the caller falls back or propagates. | Survey gates + assembly gates (pre-append) |
| `declineMark(reason)` | 7 | Records the first cause when the fallback already mutated AIR (an expansion ran, or the body was rewritten). The report at the declaration reads it; a plain `false` after a mutation would lose the reason. | Post-append decline paths |
| `assertAlways(ok, why)` | 18 | Always-on assertion of an internal law the pass itself must uphold (pseudo-instruction placement in the census, body handles). Failure = compiler bug, never input shape. | Inline, next to the law |
| `assert*` | 8 | Post-pass self-verification of the pass's own output (snapshot + rollback kit: 3 functions, `assertLowered` x1 / `assertChildren` x3 / `assertEmitOrder` x4 call sites). Failure = compiler bug, never input shape. | After rewrite, before Liveness |
| `gateFail(why)` | 18 | Post-rewrite fail-fast for gate-guaranteed impossibilities. Also usable where a value must still be produced (`orelse`, `catch`, `else =>`). Every site names the violated law. Never for input rejection. Panics through `ice`. | Post-gate assembly |
| `ice(fmt, args)` | 14 | Internal invariant violated: the facts the compiler states about its own program contradict each other, so nothing the user writes could have produced it. Panics with the violated fact. | Anywhere |
| `unreachable` | 0 | Banned in this pass: undefined behavior in a Release-built compiler (see the section below). The 2026-09-12 cleanup converted 29 sites; the last 5 stragglers followed on 2026-09-22. | - |

Counts are call sites as of 2026-10-20 (each function definition counts once when recounted):
`grep -o 'return false;\|assertAlways(\|gateFail(\|ice(\|assertLowered(\|assertChildren(\|assertEmitOrder(' work/zig-src/src/z_lower.zig | sort | uniq -c`

Decision ladder: predicate mismatch -> `false`; mutated-then-declined -> `declineMark` plus the named
report; own-output invariant -> `assert*` (or `gateFail` where a value must still be produced); internal
invariant or gate-guaranteed impossibility -> `ice`/`gateFail`. The bucket test below decides which of
these a check gets. The gate `return false`s are spec clauses with probe coverage and are never deleted
for line-count reasons.

Retired, do not reintroduce without a live caller and a Diagnostics entry below: `return .rejected`
(the `PlantSurveyOutcome` survey-union channel, died with `plantSurveyShape`) and `todo(cond, why)`
(the admitted-but-unimplemented gap log; zero callers since the flat-emitter closeout, helper
deleted 2026-09-22).

## In-process failures: which identity a failure gets

Ruling (user, 2026-10-20): classify a failure by **who can fix it**, not by where the check sits, and
write the bucket into every new check instead of re-deriving it each time.

| Bucket | Test: if this check fails, what can the user change? | Mechanism |
|---|---|---|
| User-writable shape | Their program. Reachable from source, even when the answer is "not supported yet". | `return false` (pre-append, no mutation), or `declineMark(reason)` plus the named report at the declaration. Located diagnostic, never silent. |
| Compiler self-verification | Nothing: the pass is judging the body it just wrote against its own laws. | The snapshot-and-rollback kit (`assertLowered`/`assertChildren`/`assertEmitOrder`: restore the pristine body, log `zassert … rollback`, decline `emit_shape` at the declaration), and `gateFail` where a value must still be produced. |
| Internal invariant | Nothing, and their program is not involved: two layers of the compiler disagree about a program the compiler built itself, or a registration step contradicted a law the data model states. | `ice()`: panic with the violated fact. A graceful decline here would send the search into the user's program, which cannot be the cause. |

`gateFail` panics through `ice` ("gate-guaranteed invariant violated: …"), so the loud family is `ice`
and `gateFail`. The `assert*` trio stays non-panicking on purpose: the rollback restores the body, so a
located failure is still available and one broken body does not hide the rest of the compilation. Every
other exit is a decline.

Live examples: a body holding both a source `z_call` and `@yield` (the front end admits one or the
other) -> `ice`; a `z_spawn` without its synthesized `z_call` -> `ice`; the Task head drifting from
the layout constants the emitter encodes (field moved, type changed, state variant reordered) -> `ice`,
because the head type comes from the compiler's own `lib/std/ztask.zig`; a z_fn lowered without a
snapshot -> `ice`; a switch operand of zero width -> named decline
(`body-walk-loop-switch-zero-width`); a failed post-pass verification -> `zassert … rollback` plus
`emit_shape`.

Two rules follow. First, a check does not move buckets to make its message prettier: the mixed-shape
guard was a route condition once, and it is an `ice` now that the routes are two phases. Second, an
`ice` message names the two facts that disagree, never just "unreachable" (banned outright below).

## Borrow discipline (AIR tables move on append)

The pass mutates the AIR tables while it reads them, and the tables reallocate on
growth, so a body slice borrowed before an append dangles after it (three
incidents: `writeBodyAt` 0xAA, `expandSpawnOne` v6, region members ReleaseFast
silent decline; hardening in `08045ff8`). The rules are normative for new code:

- Hold bodies through `BodyRef` (offset handle; `get()` re-derives the base from
  the live table on every read) or `BodyCursor` (the loop form; `next()`
  re-derives per step). Never bind a body slice across code that may append. The
  `ice("stale body handle")` tripwire fires in every build mode when a handle
  outlives a rollback.
- A helper that hands a body back out of the walk returns a `BodyRef`, never
  `[]const Air.Inst.Index`: the caller binding that slice across its own appends
  is exactly the bug the handle prevents (the `surveyBodyRef` shape).
- Instruction-table reads use `tagOf`/`dataOf` live per use instead of a bound
  `.items(.tag)` / `.items(.data)` slice when the enclosing function can append.
  The tables are independent: `addExtra` moves `air_extra` only, `writer.`
  appends move `air_instructions` (and usually `air_extra` too).
- The two slice primitives (`bodyOf`, `BodyRef.get`) are immediate-use only;
  never bind their result across a statement that may append.
- `work/tools/audit-borrows.py` (seven named borrow rules) is the gate, not a style
  suggestion; run it on `work/zig-src/src/z_lower.zig` after touching body
  iteration. slice_return/carrier_slice reject both spellings of the same mistake: returning the
  borrow as a bare slice, or behind a carrier type (an alias, or a struct field).

## Fail-fast primitives and the compiler build mode

The pass's safety net must not depend on how the compiler itself was built, so
the primitives are mode independent by construction:

- `ice(fmt, args)` - unconditional internal-compiler-error panic
  (`std.debug.panic`), for states that prove the lowering tables were misread.
- `gateFail(why)` - `noreturn` wrapper for a gate-guaranteed impossibility; usable
  in value positions. A hit means a gate bug or input unlike what was surveyed.
- `assertAlways(ok, why)` - statement-position invariant assertion; `std.debug.assert`
  is compiled out without runtime safety and then falls through on whatever memory
  holds, which is a silent miscompile instead of a report.

`unreachable` is therefore banned here (2026-09-12: 29 sites converted; 2026-09-22: the last
5 stragglers converted): it is
undefined behavior once the compiler is built with optimizations, so the guard can
be optimized away and execution continues on garbage. The AIR tripwire
(`verifyLoweredAir`) also runs in every build mode now; only
its diagnosis-only allocation-failure path returns early.

Build modes: `work/build.sh` pins stage3 to Debug (`-DZIG_STAGE3_OPTIMIZE=Debug`)
because a Release compiler turns its own panics into an unreportable SIGSEGV and
strips symbols, leaving crashes unattributable. The optimize level of the *compiled
program* (`ZIG_CO_ZFLAGS=-OReleaseFast`) changes none of the above: the pass runs
inside the compiler binary, not in the target.

## Diagnostics: which log lines stay

Every diagnostic line is a contract with whoever greps it later, so the set is closed and every
member has a stated purpose. Adding a line means adding it to this list.

Seeing them: `log.debug` output needs the scope filter, and a Debug build does not imply it --
`--debug-log z_lower` on the invocation, or `ZIG_CO_ZFLAGS="--debug-log z_lower" ./work/run-tests.sh`
for a corpus run. Grepping an ordinary invocation returns nothing, which reads exactly like the lines
not existing (one detour came from this: `alloc promotion` is the only measurement outlet for
on-demand promotion, so a silent filter looks like a silent mechanism).

Kept, permanently (`log.debug`, env-gated):

  * `decline step=<site>` -- one label per decline site, named rather than numbered.
    Census runs count these, and a new decline without a label is exactly how a silent rejection
    hides. A site whose label would be ambiguous carries a suffix (`step=body-walk-<shape>`,
    `step=emit-verify-<kind>`, `step=station-<kind>`, `step=yield-<kind>`).
  * `plan func=...` and `emit func=...`, one line per z_fn
    body, which bracket a function's lowering in a filtered log.
  * `func {} is_z_fn=... pseudos call=... spawn=... yield=... resume=... cancel=... task=...` --
    the per-function pseudo-instruction census; the first split when a residual pseudo-instruction escapes.
  * `survey: func=... bodies=... yields=... in_loopbody=... complete=... reason=...` -- the
    per-function survey verdict (body/yield counts, loop-body flag, completeness and its reason).
  * `frame bytes: pc= params= locals= spills= child= total= ...` -- the frame byte census
    (`work/tools/frame-bytes-census.py` parses this exact shape, group names included).
  * `frame padding: pc= params= locals= spills= child= tail=...` -- the per-group padding
  * `local promotion: defs=... slots=... frame_fields=... bytes=... max_slot=...` -- per laid-down
    frame, the values that asked for a local slot (station results, value containers, allocs, resume
    values, loop-switch operands) against the ones that took one, plus the frame's own local field
    count, bytes and largest slot. `frame_fields` must equal `slots`: a slot appended outside the
    counted tiers would otherwise read as full coverage. `bytes - max_slot` bounds what sharing
    slots could ever recover. `work/tools/frame-bytes-census.py` aggregates all of it and exits on
    either disagreement.
  * `spill promotion: defs=... slots=...` -- per laid-down frame, the register-value definitions
    the emission order offered and how many of them needed a frame slot; the gap is what the linear
    test keeps in registers. `work/tools/frame-bytes-census.py` aggregates the ratio. Logged where
    the slots are laid down, not where the analysis runs: a plan rebuild re-runs the analysis with
    an equal set, so logging there would count one body twice.
    census, parsed by the same tool.
  * `station delivery: direct=... stack=... frame=...` /
    `value block slot: stack=... frame=...` / `yield slot: direct=... frame=...` --
    the delivery-ladder census (`work/tools/check-delivery-ladder.py` parses these shapes).
  * `carried: kind=... user=... anchor=...` -- the cross-station carrier census
    (`work/tools/check-carrier-reach.py`; also read by `frame-bytes-census.py`).
  * `alloc demote: reason=...` / `alloc demote also: ...` /
    `alloc no segment: ...` / `alloc promotion: ...` /
    `note=store-of-alloc ...` -- the classification lines the demotion,
    segment and promotion analyses grep for (recorded in `docs/sessions/2026-09-18-c1-alloc-census.md`
    and the frame-bytes/ROI docs; the frame byte line is the one that has a tool of its own).
    `reason=` is the classification used when judging whether a conservative choice is a real gap or
    a redundancy, so the names are part of the analysis, not decoration.
  * `verify-store air=... air_len=... ptr=... value=...` -- the store-placement record in
    emit-verify: the shape handed to the operand check (a low AIR index is a source instruction,
    one past the end of the body at plan time is synthesized material).
  * `operand audit: ...` -- the opt-in second-opinion audit (`ZIG_CO_AUDIT_AIR_OPERANDS`,
    gate `work/tools/check-operand-audit.py`): rendering progress, no-disagreement completions,
    and early stops.
  * `zassert: ...` -- self-verification failures (dangling operand, residual pseudo-instruction, emission
    order). These only print when an invariant actually broke.
  * `zassert z_fn rollback func=...` -- rollback notice: the z_fn body admitted the input but
    post-pass verification failed, so the snapshot was restored (the body went back to its pristine
    form). One line for every z_fn body: the pass runs the expansions and the lowering as two
    phases, not as separate routes, so there is no per-route distinction left to name.
  * condition lines: `pseudo residue: ...`, `spawn skip: <reason>`,
    `resume decode-fail`, `resume inner-fail`. The residue line keeps `log.debug` on its
    already-failing branch too (`... (already failing)`): that branch runs because the user's own
    error is recorded, so the always-on channel would put a compiler-shaped line beside it.

Always-on failures (`log.err`, never env-gated):

  * `operand walk missed a reference: ...` / `operand audit: ...` -- the audit's
    failure signals (rendered-but-unreported references, printer/walk disagreements, AIR moved
    under the audit). A hit fails the gate. Never add a `log.err` line without a gate watching it.

Retired: `cfg split: TODO ...` -- died with the `todo` gap helper (2026-09-22); reintroduce only
with a live caller.

Not kept: ad-hoc probes added while investigating. Once a probe has answered its question the
finding goes into `docs/` and the probe goes away; anything worth keeping moves into the list above,
with the contract (shape and consumer) written down at the same time.

## Return conventions

- `bool`: true = admitted/lowered; false = clean reject (mutation-free only
  before appends; after the rewrite point use `gateFail`, not false).
- `?T`: optional find; null = absent, never an error (recognizers, slots).
- `Zcu.SemaError!T` / `!?T`: fallible (+ optional); the error is OOM/append/
  intern failure, never shape mismatch (shape travels false/null).
- `!bool`: fallible predicate.
- `void` / `!void`: procedures (infallible/fallible).
- `*Of` recognizers: snapshot the site struct or return null; no AIR rewrite
  during survey (rewrite happens in assembly only).
