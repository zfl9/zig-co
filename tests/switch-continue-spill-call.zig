const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZContext = struct {
    pub const Result = void;
    pub const ResumeArg = void;
};

const State = enum { start, done };

fn triple(x: u32) u32 {
    return x *% 3;
}

// The dispatch plus a value an ordinary call produced, read after a suspension: the value crosses the
// suspension, and the assertion below is what proves it came out intact.
zfn machine() void {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    const a = triple(41);
    @yield();
    std.debug.assert(a == 123);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    switch (task.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
