const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = u32;
};

const State = enum { start, done };

// A value computed from the first resume is carried across a second suspension, and the dispatch
// stands after that suspension: the spill walk (which visits the uses that follow the definition)
// is the first walk to meet the dispatch. Staged for the same lowering; the assertion below is the
// promotion check once it lands.
z_fn machine() void {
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
