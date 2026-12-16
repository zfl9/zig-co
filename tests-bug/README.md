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

An empty pool is not a green run: the engine reports `no cases matched in tests-bug/` with rc=2,
which keeps a mistyped keyword from reading as a clean suite.

`bug-zcall-store-delivery-conditional-store.zig`、`bug-zcall-store-delivery-ordered-store.zig`
与 `bug-zcall-result-conditional-return.zig` 是同一条 direct delivery 准入缺口的三份 exhibit：
`collectCallResults` 只数 laid-down reader，不要求该 reader 在调用完成点执行，于是 callee 在
`ret` 写入目标，而原读者可能在条件子体里被跳过（conditional-store）、在调用之后才执行
（ordered-store，先写的 `p.* = 10` 被提前写的 `42` 覆盖）、或来自 `.result` 目标的条件返回
（conditional-return，`p` 是外层 store delivery 提供的 result pointer）。三者当前都报 RUNFAIL。

`bug-zcall-store-delivery-packed-field.zig` 是目标指针 lowering 形状准入缺口的 exhibit：
`storeAcceptsCalleeResult` 只看指针 child 类型、volatile 与地址空间，不看 `packed_offset`，
于是 packed struct 字段的 `*u4` 指针经 `*anyopaque` 丢失 bit offset，callee 把低 nibble 当成
普通 `*u4` 写入（期望 `0x51`，实测 `0x05`，RUNFAIL）。同一 guard 缺口也覆盖低于结果对齐的
`*align(1)` 目标（见 `docs/open-issues.md` 的同条）。
