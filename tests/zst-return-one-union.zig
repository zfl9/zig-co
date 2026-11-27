// ZST return through @spawn: Result is a one-variant tagged union. Expect: .done with the only
// tag and a zero-sized payload. A zero-bit result has no caller location to take: the driver passes
// a null result pointer and the payload address is never formed.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

const One = union(enum) { only: void };

pub const ZContext = struct {
    pub const Result = One;
    pub const ResumeArg = void;
};

zfn worker() One {
    @yield();
    return .{ .only = {} };
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, {});
    switch (t.state) {
        .done => |v| switch (v) {
            .only => if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult,
        },
        else => return error.NotDone,
    }
}
