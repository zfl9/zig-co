// loop-body direct ret shape: ret falls unconditionally into loop_body (covering the
// ret-splice loop read/write path).
// Expect: PASS, RUN=0 (resume -> done(7)).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf() u32 {
    while (true) {
        _ = @yield();
        return 7;
    }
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
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 7) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
