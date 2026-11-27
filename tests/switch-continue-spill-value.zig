const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = u32;
};

const State = enum { start, done };

// The dispatch plus a value computed from the first resume and read after a further suspension,
// with a void result (so no result pointer is involved): the computed value crosses, and the
// assertion below is what proves it came out intact.
zfn machine() void {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    const v = @yield();
    const a = v *% 3;
    _ = @yield();
    std.debug.assert(a == 123);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, machine, .{});
    defer task.free(alloc);
    var n: u32 = 0;
    while (task.state == .yielded) {
        n += 1;
        @resume(task, if (n == 1) 41 else 0);
    }
    switch (task.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
