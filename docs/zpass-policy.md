# z-pass policy: reject channels + return conventions

> Closes audit #6 (reject-cause table) and #18 (return conventions).
> Counts below are re-measured on `work/zig-src/src/z_lower.zig` (2026-09-10,
> HEAD `5fb6a4da`); the rules are normative for new code in this pass.
> Companion: `zpass-marker-lifecycle.md` (marker state machine + troubleshooting).

## Reject channels: which mechanism when

| Mechanism | Count | Meaning | Phase |
|---|---|---|---|
| `return false` | 211 | Routine shape mismatch: this input is not admitted. No mutation (rollbackable); the caller falls back or propagates. | Survey gates + assembly gates (pre-append) |
| `return .rejected` | 148 | Same as false, but on the survey channel (`PlantSurveyOutcome` union). `plantSurveyShape` speaks union; assembly speaks bool. | Survey only |
| `zTodo(cond, why)` | 36 | Admitted-but-unimplemented: in-scope shape with no handler yet. Logs `cfg split: TODO {why}`, then false. The log line is the work item. Leaf side only (verified: zero comp-side uses; comp gates always bare-false). | Leaf assembly |
| `zAssert*` | 18 | Post-pass self-verification of the pass's own output (snapshot + rollback kit: `zAssertLowered`/`Children`/`EmitOrder`). Failure = compiler bug, never input shape. | After rewrite, before Liveness |
| `unreachable` | 26 | Post-rewrite fail-fast for gate-guaranteed impossibilities. Every one carries an adjacent why-comment (audit #17). Never for input rejection. | Post-gate assembly |

Decision ladder: predicate mismatch -> `false`; survey shape -> `.rejected`;
in-scope gap -> `zTodo`; own-output invariant -> `zAssert`; gate-excluded
case -> `unreachable`. The gate `return false`s are spec clauses with probe
coverage and are never deleted for line-count reasons.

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
