// A zero-bit integer result through @spawn. Expect: .done with a zero-sized u0 payload.
// A zero-bit result takes no location at all: the callee writes nothing and the driver reads
// the one value its type has.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u0;
    pub const ResumeArg = struct {};
};

zfn worker() u0 {
    _ = @yield();
    return 0;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}
