// A compositor's loop keeps a local alive across a non-inlined zcall and reads it back after the
// call: `acc` is stored into the frame before the callee runs and read again when it returns, so
// the slot is both loop-carried and live across a call. The value that crosses the call is the one
// the loop wrote (`55`): a resume re-enters the compositor at the continuation label and reads from
// the frame slot, not from a register the callee's suspension discarded.
//
// The `noinline` callee stays a real call in the optimized IR, making this the measurement shape
// for the "caller store -> callee -> caller reload" roundtrip:
//
//   ./zig build-exe -fllvm -OReleaseFast -femit-llvm-ir=<out.ll> tests/zcall-noinline-frame-local.zig
//
// A `load` of the `acc` slot after the `call fastcc` is the roundtrip. `-femit-llvm-ir` writes the
// optimized module; `--verbose-llvm-ir` writes unoptimized IR and cannot answer this. The analysis
// lives in the hidden-region contract (`docs/z-spec.md`) and
// `docs/discussions/2026-11-28-frame-noalias.md`.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

// `noinline` keeps the call in the optimized IR: without it LLVM inlines the callee and the
// roundtrip disappears for a reason that has nothing to do with the ABI.
noinline zfn callee(v: u32) u32 {
    var x = v;
    @yield();
    x = x *% 3 +% 7;
    @yield();
    return x;
}

zfn caller(n: u32) u32 {
    var acc: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        acc +%= 1;
        const r = zcall callee(acc);
        acc +%= r;
    }
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    // n = 2: acc = 1; r = callee(1) = 10; acc = 11; acc = 12; r = callee(12) = 43; acc = 55.
    const t = try @spawn(alloc, caller, .{2});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    if (t.state.done != 55) return error.Want55;
}
