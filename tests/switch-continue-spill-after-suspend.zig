const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = u32;
};

const State = enum { start, done };

// A value computed from the first resume is carried across a second suspension, and the dispatch
// stands after that suspension: both the value and the switch operand have to survive it, and the
// assertion below is what proves they did.
zfn machine() void {
    const v = @yield();
    const a = v *% 3;
    _ = @yield();
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    std.debug.assert(a == 123);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    defer root.free(alloc);
    var n: u32 = 0;
    while (root.state == .yielded) {
        n += 1;
        @resume(root, if (n == 1) 41 else 0);
    }
    switch (root.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
