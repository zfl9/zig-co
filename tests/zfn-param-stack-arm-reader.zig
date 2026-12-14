// A stack parameter read only inside an `if` arm: the tuple field load belongs in the arm, not
// in front of the branch that opens it.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker(p: u32, flag: bool) u32 {
    var acc: u32 = 1;
    if (flag) acc +%= p;
    @yield();
    return acc;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t = try @spawn(alloc, worker, .{ 9, true });
    defer t.free(alloc);
    while (t.state == .yielded) @resume(t, {});
    const got = switch (t.state) {
        .done => |value| value,
        else => return error.NotDone,
    };
    if (got != 10) return error.ValueMismatch;
}
