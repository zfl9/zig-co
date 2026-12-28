const std = @import("std");
const dep = @import("dep");

pub const module_marker = "main";

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;

    pub fn on_finish(self: *@This(), task: *@Task()) void {
        _ = self;
        _ = task;
        std.debug.print("hook=main\n", .{});
    }
};

pub fn main() !void {
    if (!std.mem.eql(u8, @import("this").module_marker, module_marker))
        return error.SelfMarkerMismatch;
    if (!std.mem.eql(u8, dep.self_marker(), "dep"))
        return error.DepMarkerMismatch;
    const alloc = std.heap.page_allocator;
    const task = try @spawn(alloc, dep.root, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 5) return error.BadResult,
        else => return error.NotDone,
    }
}
