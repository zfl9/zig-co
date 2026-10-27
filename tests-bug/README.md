# tests-bug -- triage inbox

This directory holds genuine bug exhibits only: a case that fails, crashes, or returns a wrong
value and is waiting on a compiler fix. It is normally empty; `./work/run-bug.sh` runs the pool.

Do not store resolved-bug history here. Booking and disposition rules are in
`docs/conventions.md` §3; the resolved ledger through 2026-10-16 is archived at
`docs/archive/2026-10-27-tests-bug-ledger.md`, and the full history is in git log and
`docs/sessions/`.
