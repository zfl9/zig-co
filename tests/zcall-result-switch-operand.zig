// The `zcall` result used directly as a `switch` operand, in a suspension-bearing body. The
// operand is read into a register before the dispatch, so the switch compares against a value
// rather than against the call site. Expect: 2 for `.b`.
//
// A pass refusal named `body-walk-switch-operand` covers the case where the operand still names
// the call site, and `tests/zcall-result-cond.zig` covers the same placement for a branch. No
// program reaches the refusal: the operand this test pins is what the walk is handed.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const Kind = enum { a, b };

zfn classify(n: u32) Kind {
    _ = @yield();
    return if (n == 0) .a else .b;
}

zfn driver(n: u32) u32 {
    switch (zcall classify(n)) {
        .a => return 1,
        .b => return 2,
    }
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const t = try @spawn(gpa_state.allocator(), driver, .{7});
    defer t.free(gpa_state.allocator());
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 2) return error.BadResult,
        else => return error.NotDone,
    }
}
