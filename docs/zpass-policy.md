# z-pass policy: reject channels + return conventions

> Closes audit #6 (reject-cause table) and #18 (return conventions).
> Counts below are re-measured on `work/zig-src/src/z_lower.zig` (2026-09-12,
> after the internal helper rename and the `unreachable` cleanup); the rules are
> normative for new code in this pass.
> Companion: `archive/2026-09-10-marker-lifecycle.md` (marker state machine + troubleshooting, plant-pipeline era).

## Reject channels: which mechanism when

| Mechanism | Count | Meaning | Phase |
|---|---|---|---|
| `return false` | 227 | Routine shape mismatch: this input is not admitted. No mutation (rollbackable); the caller falls back or propagates. | Survey gates + assembly gates (pre-append) |
| `return .rejected` | 148 | Same as false, but on the survey channel (`PlantSurveyOutcome` union). `plantSurveyShape` speaks union; assembly speaks bool. | Survey only |
| `todo(cond, why)` | 42 | Admitted-but-unimplemented: in-scope shape with no handler yet. Logs `cfg split: TODO {why}`, then false. The log line is the work item. Leaf side only (verified: zero comp-side uses; comp gates always bare-false). | Leaf assembly |
| `assertAlways(ok, why)` | 2 | Always-on invariant assertion of an internal law (marker placement in the census). Failure = compiler bug, never input shape. | Inline, next to the law |
| `assert*` | 9 | Post-pass self-verification of the pass's own output (snapshot + rollback kit: `assertLowered`/`Children`/`EmitOrder`). Failure = compiler bug, never input shape. | After rewrite, before Liveness |
| `gateFail(why)` | 32 | Post-rewrite fail-fast for gate-guaranteed impossibilities. Also usable where a value must still be produced (`orelse`, `catch`, `else =>`). Every site names the violated law. Never for input rejection. | Post-gate assembly |
| `unreachable` | 0 | Banned in this pass: undefined behavior in a Release-built compiler (see the section below). | - |

Decision ladder: predicate mismatch -> `false`; survey shape -> `.rejected`;
in-scope gap -> `todo`; own-output invariant -> `assert*`; gate-excluded case
-> `gateFail`. The gate `return false`s are spec clauses with probe coverage and
are never deleted for line-count reasons.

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
  is exactly the bug the handle prevents (the `flatCfgBodyRef` shape).
- Instruction-table reads use `tagOf`/`dataOf` live per use instead of a bound
  `.items(.tag)` / `.items(.data)` slice when the enclosing function can append.
  The tables are independent: `addExtra` moves `air_extra` only, `writer.`
  appends move `air_instructions` (and usually `air_extra` too).
- The two slice primitives (`bodyOf`, `BodyRef.get`) are immediate-use only;
  never bind their result across a statement that may append.
- `work/tools/audit-borrows.py` (rules R1-R7) is the gate, not a style
  suggestion; run it on `work/zig-src/src/z_lower.zig` after touching body
  iteration. R6/R7 reject both spellings of the same mistake: returning the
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

`unreachable` is therefore banned here (2026-09-12, all 29 sites converted): it is
undefined behavior once the compiler is built with optimizations, so the guard can
be optimized away and execution continues on garbage. The two AIR tripwires
(`verifyIncomingAir`, `verifyLoweredAir`) also run in every build mode now; only
their diagnosis-only allocation-failure path returns early.

Build modes: `work/build.sh` pins stage3 to Debug (`-DZIG_STAGE3_OPTIMIZE=Debug`)
because a Release compiler turns its own panics into an unreportable SIGSEGV and
strips symbols, leaving crashes unattributable. The optimize level of the *compiled
program* (`ZIG_CO_ZFLAGS=-OReleaseFast`) changes none of the above: the pass runs
inside the compiler binary, not in the target.

## Diagnostics: which `log.debug` lines stay

Every diagnostic line is a contract with whoever greps it later, so the set is closed and every
member has a stated purpose. Adding a line means adding it to this list.

Kept, permanently:

  * `flat cfg decline step=<site>` -- one label per decline site, named rather than numbered.
    Census runs count these, and a new decline without a label is exactly how a silent rejection
    hides. A site whose label would be ambiguous carries a suffix (`step=body-walk-<shape>`,
    `step=emit-verify-<kind>`, `step=station-<kind>`, `step=yield-<kind>`).
  * `flat cfg frame bytes: pc= params= locals= spills= child= total=` -- the frame byte census
    (`work/tools/frame-bytes-census.py` parses this exact shape, group names included).
  * `flat cfg alloc demote: reason=<reason>` / `flat cfg alloc no segment: ...` / `flat cfg alloc
    promotion: ...` / `flat cfg note=store-of-alloc ...` -- the classification lines the demotion,
    segment and promotion analyses grep for (recorded in `docs/sessions/2026-09-18-c1-alloc-census.md`
    and the frame-bytes/ROI docs; the frame byte line is the one that has a tool of its own).
    `reason=` is the classification used when judging whether a conservative choice is a real gap or
    a redundancy, so the names are part of the analysis, not decoration.
  * `zassert: ...` -- self-verification failures (dangling operand, residual marker, emission
    order, rollback notices). These only print when an invariant actually broke.
  * condition lines: `flat cfg marker residue: ...`, `flat cfg spawn skip: <reason>`,
    `resume decode-fail`, `resume inner-fail`, `cfg split: TODO <reason>`.
  * progress bounds: `flat cfg plan func=...` and `flat cfg emit func=...`, one line per z_fn
    body, which bracket a function's lowering in a filtered log.

Not kept: ad-hoc probes added while investigating. Once a probe has answered its question the
finding goes into `docs/` and the probe goes away; anything worth keeping moves into the list above,
with the contract (shape and consumer) written down at the same time.

## Return conventions

- `bool`: true = admitted/lowered; false = clean reject (mutation-free only
  before appends; after the rewrite point use `unreachable`, not false).
- `?T`: optional find; null = absent, never an error (recognizers, slots).
- `Zcu.SemaError!T` / `!?T`: fallible (+ optional); the error is OOM/append/
  intern failure, never shape mismatch (shape travels false/null).
- `!bool`: fallible predicate.
- `void` / `!void`: procedures (infallible/fallible).
- `*Of` recognizers: snapshot the site struct or return null; no AIR rewrite
  during survey (rewrite happens in assembly only).
