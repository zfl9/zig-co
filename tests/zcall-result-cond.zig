// The `zcall` result used directly as an `if` condition. The delivery placement gives the result a
// place before the walk reaches the branch, so the condition arrives as a register value and the
// body walk never sees a call site there. Expect: 1, and the false arm is never taken.
//
// A pass refusal named `body-walk-cond-call-site` covers the case where a condition still names
// the call site. No program reaches it: the arm this test exercises is what Sema and the delivery
// placements produce for the shape, so the refusal is a decode backstop rather than a shape.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn ready() bool {
    _ = @yield();
    return true;
}

zfn driver() u32 {
    if (zcall ready()) return 1;
    return 2;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const t = try @spawn(gpa_state.allocator(), driver, .{});
    defer t.free(gpa_state.allocator());
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
