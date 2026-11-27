// A compositor's loop keeps a local alive across a non-inlined zcall, and reads it back after the
// call: `acc` is stored into the frame before the callee runs and read again when the callee returns,
// so the slot is both loop-carried and live across a call.
//
// Two things are pinned here. Semantically, the value that crosses the call is the one the loop
// wrote (`55` below): a resume re-enters the compositor at the continuation label and the read must
// come from the frame slot, not from a register the callee's suspension discarded. Structurally the
// case is the measurement shape for the "caller store -> callee -> caller reload" roundtrip: the
// callee is `noinline` so it stays a real call in the optimized IR, and reading that IR shows
// whether the store/reload pair survived:
//
//   ./zig build-exe -fllvm -OReleaseFast -femit-llvm-ir=<out.ll> tests/zcall-noinline-frame-local.zig
//
// A `load` of the `acc` slot after the `call fastcc` is the roundtrip. The analysis of why no
// frontend-emittable attribute removes it (and what would) lives in `docs/closed-issues.md` under
// "hidden parameters' `noalias`"; this case is the shape that analysis was measured on. Note that
// `--verbose-llvm-ir` is unoptimized IR and cannot answer this question.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

// `noinline` keeps the call in the optimized IR: without it LLVM inlines the callee and the
// roundtrip disappears for a reason that has nothing to do with the ABI.
noinline zfn callee(v: u32) u32 {
    var x = v;
    _ = @yield();
    x = x *% 3 +% 7;
    _ = @yield();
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
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    // n = 2: acc = 1; r = callee(1) = 10; acc = 11; acc = 12; r = callee(12) = 43; acc = 55.
    const t = try @spawn(alloc, caller, .{2});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    if (t.state.done != 55) return error.Want55;
}
