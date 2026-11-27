// A `switch` whose operand is a `zcall` void result. Expect: 1.
// The switch has only an else arm, so no value comparison is needed; the void result becomes the
// void value while the call itself still drives the callee.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn callee() void {
    _ = @yield();
}

zfn caller() u32 {
    switch (zcall callee()) {
        else => return 1,
    }
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, caller, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
