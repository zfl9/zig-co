# tests-bug -- booked bug exhibits

This directory holds genuine bug exhibits only: a case that fails, crashes, or returns a wrong
value while a compiler fix is pending. `./work/run-bug.sh` runs the pool; it reports `CRASH` for a
booked crash, and an empty or unmatched pool exits rc=2 with `no cases matched in tests-bug/`.

Booking and disposition rules live in `docs/conventions.md` §3. Current diagnosis, repair route,
and acceptance criteria live in `docs/open-issues.md`; each file header carries its own reproduction
command and assertion.

## Current bookings

| exhibit | symptom |
|---|---|
| `bug-bitcast-array-auto-struct-layout-crash.zig` | `@bitCast` of `[1]Auto` (auto-layout struct element) aborts in `src/Sema/bitcast.zig` at the layout assertion |
| `bug-bitcast-array-error-set-layout-crash.zig` | the same abort for `[1]anyerror` |
| `bug-bitcast-array-optional-layout-crash.zig` | the same abort for `[1]?u8` |
| `void-switch-ordinary.zig` | a zero-bit switch operand in an ordinary function aborts in `airSwitchBr` |

Fix each exhibit into a graceful reject or a passing test, then remove it from this directory.
