// A [1]u0 result through @spawn. Expect: .done with a zero-sized payload.
// The array has no bytes, but its element is a zero-bit integer that the value lowering must skip.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = [1]u0;
    pub const ResumeArg = struct {};
};

zfn worker() [1]u0 {
    _ = @yield();
    return .{0};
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
