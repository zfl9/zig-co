// A local initialized by `@yield()` has one store after the resume. The resume value itself stays
// direct (resume values have no stack gear), while the local's storage stays on the stack when
// every use shares the resume segment that store establishes.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn worker() u32 {
    var x: u32 = @yield();
    _ = &x;
    return x;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    if (task.state != .yielded) return error.NotYielded;
    @resume(task, 9);
    switch (task.state) {
        .done => |value| if (value != 9) @panic("initialized yield local"),
        else => @panic("task did not finish"),
    }
}
