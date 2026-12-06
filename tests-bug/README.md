# tests-bug -- triage inbox

This directory holds genuine bug exhibits only: a case that fails, crashes, or returns a wrong
value and is waiting on a compiler fix. It is normally empty; `./work/run-bug.sh` runs the pool.

Do not store resolved-bug history here. Booking and disposition rules are in
`docs/conventions.md` §3; resolved-bug history lives in git log, not in this tree.

## Current bookings

None.

An empty pool is not a green run: the engine reports `no cases matched in tests-bug/` with rc=2,
which keeps a mistyped keyword from reading as a clean suite.
