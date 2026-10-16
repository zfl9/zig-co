const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = u32;
};

const State = enum { start, done };

// The dispatch plus a value computed from the first resume and read after a further suspension,
// with a void result (so no result pointer is involved): the value needs a frame slot, and the
// first rewrite walk to meet the dispatch is the spill walk. Staged for the same lowering; the
// assertion below is the promotion check once it lands.
z_fn machine() void {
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
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, machine, .{});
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
