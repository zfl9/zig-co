const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

const State = enum { start, done };

fn triple(x: u32) u32 {
    return x *% 3;
}

// The dispatch plus a value a plain call produced, read after a suspension: the value crosses, so
// it needs a frame slot and the first rewrite walk to meet the dispatch is the spill walk. Staged
// for the same lowering; the assertion below is the promotion check once it lands.
z_fn machine() void {
    sw: switch (@as(State, .start)) {
        .start => continue :sw .done,
        .done => {},
    }
    const a = triple(41);
    _ = @yield();
    std.debug.assert(a == 123);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
    while (root.state == .yielded) @resume(root, .{});
    switch (root.state) {
        .done => {},
        else => return error.LdoneBroken,
    }
}
