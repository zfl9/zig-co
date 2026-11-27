// zero-width yield value shape: ResumeArg=struct{} with a real use point (return).
// Expect: PASS, RUN=0 (resume(.{}) -> done).
const std = @import("std");
const settleAndFree = @import("lib/task.zig").settleAndFree;
const Heap = @import("lib/Heap.zig");
const U = struct {};
pub const ZTaskContext = struct {
    pub const Result = U;
    pub const ResumeArg = U;
};

zfn leaf() U {
    const v = @yield();
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{});
    defer settleAndFree(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, U{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
}
