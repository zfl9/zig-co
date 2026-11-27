// A runtime value read only as a `zcall` operand. The operand is read before the call suspends, so
// the value must stay in its own home and take no frame slot. The lowering log's
// `register-value-placement` line is the observable: `check-placement-reach.py` pins its exact
// counts, because a value assertion alone cannot tell a direct read from a spill that happens to
// read back correctly.
//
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

zfn operand_read(seed: u32) u32 {
    const v = seed + 1;
    return zcall idx(v);
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const t = try @spawn(gpa.allocator(), operand_read, .{41});
    defer t.free(gpa.allocator());
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}
