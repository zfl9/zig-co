# tests-bug -- triage inbox

This directory holds genuine bug exhibits only: a case that fails, crashes, or returns a wrong
value and is waiting on a compiler fix. It is normally empty; `./work/run-bug.sh` runs the pool.

Do not store resolved-bug history here. Booking and disposition rules are in
`docs/conventions.md` §3; resolved-bug history lives in git log, not in this tree.

## Current bookings

The three `bug-zfn-*-strip-*` roots are batch roots, not standalone cases. The defect needs a
batch root (root `ZContext` plus an imported case with its own `ZContext`) together with
`-fstrip` and safety-off (`-OReleaseFast -fstrip` or `-OReleaseSmall`). The same source in Debug,
ReleaseFast without `-fstrip` and ReleaseSafe `-fstrip` passes. `lib/` holds the fixture cases
and a local copy of the batch dispatcher; it is a helper directory, not a suite.

`run-bug.sh` compiles and runs each root with no argv, so these three roots report RUNFAIL with
`usage: ... <case> | --list` even in Debug. That failure is a booking artifact, not the bug
being tracked. Reproduce the tracked defect by compiling the root with the release flags given
in its header and passing the case name from `z_cases` to the binary. A booking clears by fixing
the compiler, promoting the case to `tests/`, and deleting the exhibit and its fixture, not by
making the zero-argv invocation pass.
