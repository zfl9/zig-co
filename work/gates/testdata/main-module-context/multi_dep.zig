const std = @import("std");

pub const module_marker = "dep";

pub fn self_marker() []const u8 {
    return @import("this").module_marker;
}

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        _ = self;
        _ = task;
        std.debug.print("hook=dep\n", .{});
    }
};

zfn child() u32 {
    @yield();
    return 5;
}

pub zfn root() u32 {
    @yield();
    const alloc = std.heap.page_allocator;
    const task = @spawn(alloc, child, .{}) catch return 0;
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    return switch (task.state) {
        .done => |value| value,
        else => 0,
    };
}
