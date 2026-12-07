// Booked bug: a zero-bit switch operand in an ordinary function, with no z-dialect involvement,
// reaches the LLVM backend as a runtime `loop_switch_br`. `airSwitchBr` plans its jump table on two
// premises the shape violates: that the operand has runtime bits (`void` fails its tag whitelist,
// a zero-bit enum or int reaches `Builder.intType(0)`), and that the case list is non-empty
// (`switchCaseItemRange` unwraps a null range). The crash is upstream 0.15.2 behavior; the z pass
// folds the same shape into the first item-carrying case instead (`tests/zst-loop-switch-*`), which
// keeps "the pass invented the crash" and "the shape was already fatal" distinguishable.
//
// Reproduce with the stage3 binary built at source stamp
// abd65470c59ccbda5eb85a3d0ee025c22620eeb2a500128e5383efc27f8bffdf:
//   ZIG_LOCAL_CACHE_DIR=work/cache/local ZIG_GLOBAL_CACHE_DIR=work/cache/global \
//     ./zig build-exe -fno-emit-bin -O Debug tests-bug/void-switch-ordinary.zig
// rc=134, with the stack starting at `airSwitchBr`, `src/codegen/llvm.zig:6817`
// (`else => unreachable`). Before the move, `ZIG_CO_ALLOW_STALE=1 ./work/run-probe.sh
// void-switch-ordinary` reported CRASH 1/1. The checked-out tree has since advanced to
// a546e17d2b8c6c3c3b26157630298e76b7df1e99581d946e215673994cef1cf8 through comment-only
// `src/Zcu.zig` edits; recheck after the next build before closing.
//
// Repair route: port the upstream zero-bit fold (Sema folds a `onePossibleValue` operand into a
// `loop`/`block` and emits `repeat` for `continue`; `switchCaseItemRange` becomes nullable), or
// give the backend an equivalent fold. Then promote this file to `tests/`, where its existing
// assertion pins `machine() == 1`, and delete it from `tests-bug/`.
fn machine() u32 {
    var n: u32 = 0;
    sw: switch (@as(void, {})) {
        else => {
            if (n >= 1) break :sw;
            n += 1;
            continue :sw {};
        },
    }
    return n;
}

pub fn main() void {
    if (machine() != 1) @panic("want 1");
}
