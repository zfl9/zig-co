// `Task.entry` is a reserved head field, and reading it is legal: this case reads the same field
// twice and requires the stored function pointer to be stable. Calling through it is not a
// supported user channel -- it bypasses the drive state machine, the resume protocol and the
// cancel guard -- so this file deliberately never calls it. The source type is the four-parameter
// erased signature; a build with error tracing adds a leading trace parameter only at the machine
// calling convention, and the reflection type still shows the four source parameters.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
const Entry = *const fn (*anyopaque, *anyopaque, ?*anyopaque, ?*const anyopaque) std.co.DriveStatus;

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn root() u32 {
    const task = @task();
    if (@TypeOf(task.entry) != Entry) return 2;
    const first = task.entry;
    const second = task.entry;
    if (first != second) return 1;
    @yield();
    return 42;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, root, .{});
    defer settle_and_free(task, alloc);
    if (task.state != .yielded) return error.WantYielded;
    @resume(task, {});
    switch (task.state) {
        .done => |value| if (value != 42) return error.BadResult,
        else => return error.WantDone,
    }
}
