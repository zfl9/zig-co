// error: ZTaskContext.on_finish must be an ordinary function, not a z_fn
// The pass calls the terminal hook directly, with the two declared parameters and nothing else,
// while a z_fn's machine signature appends the three hidden actor parameters and returns ActorRet.
// The report sits on the hook's own declaration: validating the context needs the hook's signature,
// so the shape used to surface as "dependency loop detected" instead.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub z_fn on_finish(self: *@This(), task: *@Task()) void {
        _ = self;
        _ = task;
        _ = @yield();
    }
};

z_fn leaf() u32 {
    _ = @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, leaf, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
