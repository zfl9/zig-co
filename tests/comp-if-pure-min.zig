// 1b-5a pure form: one zcall in each arm plus a constant tail ret (no tail call site, no tail pure
// segment; g asserts arm execution).
// Expect: PASS (c=true: leaf(1) -> g=1 -> 42; c=false: leaf(10) -> g=10 -> 42).
// The mixed form (arm call site plus tail call site / tail pure segment) is 1b-5c, see comp-if-dual-sites-min.
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn comp(c: bool) u32 {
    if (c) {
        zcall leaf(1);
    } else {
        zcall leaf(10);
    }
    return 42;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    {
        const t = try @spawn(alloc, comp, .{true});
        defer settle_and_free(t, alloc);
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded1,
        }
        @resume(t, .{});
        switch (t.state) {
            .done => |v| {
                if (v != 42) return error.BadRes1;
            },
            else => return error.NotDone1,
        }
        if (g != 1) return error.ValueMismatch;
    }
    g = 0;
    {
        const t = try @spawn(alloc, comp, .{false});
        defer settle_and_free(t, alloc);
        switch (t.state) {
            .yielded => {},
            else => return error.NotYielded2,
        }
        @resume(t, .{});
        switch (t.state) {
            .done => |v| {
                if (v != 42) return error.BadRes2;
            },
            else => return error.NotDone2,
        }
        if (g != 10) return error.ValueMismatch;
    }
}
