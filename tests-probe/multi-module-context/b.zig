// Second module of the two-module context probe: it declares a ZTaskContext of its own, which the
// compiler must ignore. The spec's contract is the root scope's context, and "root" resolves to the
// compilation's root module, so every task in this compilation uses a.zig's context and hook. This
// module's on_finish prints a different name: a regression that made the context per module shows up
// as that name in the output, or as the pass's validation assertion.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        std.debug.print("hook=B\n", .{});
        _ = self;
        _ = task;
    }
};

z_fn child_b() u32 {
    _ = @yield();
    return 5;
}

pub z_fn driver_b() u32 {
    _ = @yield();
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = @spawn(gpa.allocator(), child_b, .{}) catch return 0;
    while (t.state == .yielded) @resume(t, .{});
    return t.state.done;
}
