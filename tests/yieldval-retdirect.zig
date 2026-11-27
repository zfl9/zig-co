// A return pointing directly at a cross-suspend value: no local holds it, so the ret operand reads
// the yield's resume value from the `.resuming` payload in place.
// Expect: PASS, RUN=0 (resume(41) -> done(41)).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

zfn leaf() u32 {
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
    @resume(t, 41);
    switch (t.state) {
        .done => |rv| {
            if (rv != 41) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
