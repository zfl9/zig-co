# tests-bug -- triage inbox

This directory holds genuine bug exhibits only: a case that fails, crashes, or returns a wrong
value and is waiting on a compiler fix. It is normally empty; `./work/run-bug.sh` runs the pool.

Do not store resolved-bug history here. Booking and disposition rules are in
`docs/conventions.md` §3; resolved-bug history lives in git log, not in this tree.

## Current bookings

Three `bug-bitcast-array-*-layout-crash` exhibits are compile-time compiler crashes rather than
runtime failures. In each case the array element has no guaranteed in-memory layout (auto-layout
struct, non-pointer-like optional, error set); `zirBitcast` accepts the array anyway, and a
comptime-known value reaches the `hasWellDefinedLayout` assertion in `src/Sema/bitcast.zig:85`
with rc=134. The same auto-struct array with a runtime-unknown value compiles, so the two paths
disagree. `./zig ast-check` passes; each file header gives the `build-exe` command and the stage3
binary's build stamp `4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab`, where the
pool reproduces (`crash=4/4`).

`run-bug.sh` reports CRASH for these exhibits, which is the booked symptom. A booking clears by
adding the element-layout guard in `zirBitcast`, promoting the cases to `tests-reject/` with pinned
diagnostics, and deleting the exhibits from this directory.

`void-switch-ordinary.zig` moved here from `tests-probe/`, where it reported CRASH 1/1. Its
zero-bit switch operand stays runtime in an ordinary function and panics in `airSwitchBr` at
`src/codegen/llvm.zig:6818`; the behavior is upstream 0.15.2, not a lowering-pass invention, and
`tests/zst-loop-switch-*` pins the folded shape inside the pass. The file already asserts
`machine() == 1`, so a fix promotes it to `tests/` unchanged rather than to `tests-reject/`.

`bug-drive-status-field-default-resume.zig` is a normal `build-exe` reproduction (the test-build
reflection path in the field-default report is not required). A struct field default value
references an ordinary function containing `@resume`; instantiating `Req{}` resolves the default
and reaches that function before any zfn declaration publishes `std.co.DriveStatus`, so
`z_lowering` fails with `could not read the @resume or @cancel drive (drive-status-missing)`.
`./work/run-bug.sh bug-drive-status-field-default-resume` reports CRASH 1/1. The fix belongs in
Sema's task contract/type publication path; after it lands, promote the case to `tests/` and
delete the exhibit from this pool.

An empty pool is not a green run: the engine reports `no cases matched in tests-bug/` with rc=2,
which keeps a mistyped keyword from reading as a clean suite.
