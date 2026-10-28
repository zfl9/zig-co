// A `switch` whose operand is a `z_call` void result. Expect: 1.
// The switch has only an else arm, so no value comparison is needed; the call result is still a
// pseudo-instruction, and emitSwitch currently rejects every call-site operand by name.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn child() void {
    _ = @yield();
}

z_fn parent() u32 {
    switch (z_call child()) {
        else => return 1,
    }
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const a = gpa_state.allocator();
    const t = try @spawn(a, parent, .{});
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 1) return error.BadResult,
        else => return error.NotDone,
    }
}
