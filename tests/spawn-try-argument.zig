// `try` used as an init-argument of `@spawn` inside a zfn: the spawn's argument table is kept in
// extra words, so the operand walk has to rewrite that table as well as the AIR payloads. The raw
// audit refuses a spawn argument that still names the try, so a passing run pins the rewrite.
// Two sites cover the tuple's first and second element positions.
// Expect: RUN=0, success task done == 51.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = error{ OutOfMemory, Zero }!u32;
    pub const ResumeArg = void;
};

fn fallible(v: u32) error{Zero}!u32 {
    if (v == 0) return error.Zero;
    return v * 2;
}

zfn leaf(v: u32) error{ OutOfMemory, Zero }!u32 {
    @yield();
    return fallible(v);
}

zfn leaf_with_offset(offset: u32, v: u32) error{ OutOfMemory, Zero }!u32 {
    @yield();
    return try fallible(v) + offset;
}

zfn worker(alloc: std.mem.Allocator, v: u32) error{ OutOfMemory, Zero }!u32 {
    @yield();

    const first_task = try @spawn(alloc, leaf, .{try fallible(v)});
    defer first_task.free(alloc);
    while (first_task.state == .yielded) @resume(first_task, {});

    const second_task = try @spawn(alloc, leaf_with_offset, .{ @as(u32, 7), try fallible(v + 1) });
    defer second_task.free(alloc);
    while (second_task.state == .yielded) @resume(second_task, {});

    return (try first_task.state.done) + (try second_task.state.done);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();

    const task = try @spawn(alloc, worker, .{ alloc, @as(u32, 5) });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if ((try task.state.done) != 51) return error.Want51;
}
