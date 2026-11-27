// Runtime and comptime parameters interleaved as runtime, comptime type, runtime. Expect: 3. The
// frame has two runtime params; the comptime position must not shift their slots.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn f(a: u32, comptime T: type, b: u32) u32 {
    _ = @yield();
    _ = T;
    return a + b;
}

pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const a = gpa_state.allocator();
    const t = try @spawn(a, f, .{ 1, u32, 2 });
    defer t.free(a);
    while (t.state == .yielded) @resume(t, .{});
    switch (t.state) {
        .done => |v| if (v != 3) return error.BadResult,
        else => return error.NotDone,
    }
}
