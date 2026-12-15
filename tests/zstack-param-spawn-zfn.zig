// A zfn host spawning a stack-parameter callee inside a loop. The spawn expansion adds a
// per-site StackParams alloca to the host body, writes its tuple fields, and passes the tuple as
// the fourth argument of the first drive. The host's own parameter is read inside the loop and
// never after the final yield, so it is stack-passed too; the child reads its parameters on its
// first drive before yielding.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn child(a: u32, b: u64) u32 {
    const acc: u32 = a +% @as(u32, @truncate(b));
    @yield();
    return acc;
}

zfn parent(seed: u32) u32 {
    var total: u32 = 0;
    var i: u32 = 0;
    while (i < 2) : (i += 1) {
        const child_task = @spawn(std.heap.page_allocator, child, .{ seed +% i, @as(u64, i) }) catch return 0;
        while (child_task.state == .yielded) @resume(child_task, {});
        const contribution: u32 = switch (child_task.state) {
            .done => |value| value,
            else => 0,
        };
        child_task.free(std.heap.page_allocator);
        total +%= contribution;
    }
    @yield();
    return total;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, parent, .{10});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got = switch (task.state) {
        .done => |value| value,
        else => return error.NotDone,
    };
    if (got != 22) return error.ValueMismatch;
}
