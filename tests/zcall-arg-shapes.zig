// A zcall argument is an ordinary expression: the comment in net-timeout-cancel claimed it had to
// be a simple one, which the pass does not bear out. A binary expression, a nested ordinary call and a
// pre-bound local all go through, and the result is the sum of what each leaf returned.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}

fn double(v: u32) u32 {
    return v * 2;
}

zfn caller(seed: u32) u32 {
    const a = zcall leaf(seed + 1);
    const b = zcall leaf(double(seed));
    const bound: u32 = seed * 3;
    const c = zcall leaf(bound);
    return a + b + c;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, caller, .{2});
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, .{});
    // 3 + 4 + 6
    if (t.state.done != 13) return error.ResultWant13;
}
