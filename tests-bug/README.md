# tests-bug -- booked bug exhibits

Each top-level `.zig` file reproduces one known compiler bug: it fails, crashes, or returns a
wrong value while a fix is pending. `./work/run-bug.sh` runs the pool; a compiler crash is
reported as `CRASH`, and an empty or unmatched pool exits `rc=2` with
`no cases matched in tests-bug/`.

Booking and disposition rules live in `docs/workflow.md` §4. Current diagnosis, repair route, and
acceptance criteria live in `docs/open-issues.md`; each file header carries its reproduction command
and assertion.

## Current bookings

| exhibit | symptom |
|---|---|
| `bitcast-array-of-auto-struct.zig` | `@bitCast` of `[1]Auto` (auto-layout struct element) aborts in `src/Sema/bitcast.zig` at the layout assertion |
| `bitcast-array-of-error-set.zig` | `@bitCast` of `[1]anyerror` aborts at the same layout assertion |
| `bitcast-array-of-optional.zig` | `@bitCast` of `[1]?u8` aborts at the same layout assertion |
| `void-switch-ordinary.zig` | a `switch` on a zero-bit operand in an ordinary function aborts in `airSwitchBr` |

Fix each exhibit, then move it to `tests/` as a passing test or `tests-reject/` as a graceful
rejection.
