// A runtime [1]u0 result through @spawn. Expect: .done, zero-sized.
// The literal-return test (`zst-scalar-array-u0-return`) covers the fold; keeping the array in a
// runtime local forces the value path instead.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = [1]u0;
    pub const ResumeArg = struct {};
};

zfn worker(flag: bool) [1]u0 {
    var a: [1]u0 = .{0};
    if (flag) a[0] = 0;
    _ = @yield();
    return a;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, worker, .{true});
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (@sizeOf(@TypeOf(v)) != 0) return error.BadResult;
        },
        else => return error.NotDone,
    }
}
