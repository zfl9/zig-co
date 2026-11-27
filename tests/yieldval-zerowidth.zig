// zero-width yield value shape: ResumeArg=struct{} with a real use point (return).
// Expect: PASS, RUN=0 (resume(.{}) -> done).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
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
    defer settle_and_free(t, alloc);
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
