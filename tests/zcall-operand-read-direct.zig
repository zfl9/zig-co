// A runtime value read only as a `zcall` operand. The operand is read before the call suspends, so
// the value must stay in its own home and take no frame slot. The lowering log's
// `register-value-placement` line is the observable: `check-placement-reach.py` pins its exact
// counts, because a value assertion alone cannot tell a direct read from a spill that happens to
// read back correctly.
//
// Expect: 42.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn idx(v: u32) u32 {
    @yield();
    return v;
}

zfn operand_read(seed: u32) u32 {
    const v = seed + 1;
    return zcall idx(v);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const t = try @spawn(heap.allocator(), operand_read, .{41});
    defer t.free(heap.allocator());
    while (t.state == .yielded) @resume(t, {});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}
