// zero-width yield value nested shape: a struct{} yield inside an if-expression arm travels
// out via br (a real user br operand).
// Expect: PASS, RUN=0 (k=1 -> resume(.{}) -> done(7)).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
const U = struct {};
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = U;
};

zfn leaf(k: u32) u32 {
    const v = if (k > 0) @yield() else U{};
    _ = v;
    return 7;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{1});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, U{});
    switch (t.state) {
        .done => |rv| {
            if (rv != 7) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
