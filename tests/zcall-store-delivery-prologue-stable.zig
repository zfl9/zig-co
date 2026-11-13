// The control for the store-delivery bug booked in `tests-bug/store-filled-*.zig`: a zcall result
// whose single consumer is a store succeeds exactly when the destination pointer is derived in the
// lowering's prologue.
//
// `var a: u32` is promoted to a frame `locals` slot, and `rewriteStorage` re-points the `alloc`'s
// uses at the field pointer the prologue derives. That instruction sits in the entry block, which
// every drive re-enters, so it dominates every continuation -- handing the child that address as
// its result location is sound, and the child's write lands where the caller later reads.
//
// The lowering log for this shape is `call-result-placement: total=1 direct=1`, and the emitted
// entry block is where the destination comes from:
//
//   Entry:
//     %4 = getelementptr ... ptr %2, i32 0, i32 2   <- the `locals` slot for `a`
//   ZLabel1:
//     %13 = call fastcc i1 @idx(ptr %0, ptr %1, ptr %12, ptr %5)
//
// This pin is what keeps a fix for the booked cases from disabling direct store delivery outright:
// a destination the prologue establishes has to keep taking the child's write, and only a
// destination that is not prologue-stable may fall back to a caller-side slot.
//
// Contrast with `tests-bug/store-filled-param.zig`, where the same delivery hands the child a
// parameter's `.arg` and the child writes through `undef`.
// Expect: 42.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_local() u32 {
    var a: u32 = 0;
    a = zcall idx(42);
    return a;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const t = try @spawn(gpa.allocator(), store_local, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}
