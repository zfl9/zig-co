// Boundary survey bnd-try-yield: try/catch (an ordinary fallible call) coexisting with zcall.
// Expect (flatten status quo): REJECT (try/try_cold land in the deny-list, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (with v=5 done payload == 100, hand-computed, pending run verification).
const std = @import("std");
const settle_and_free = @import("lib/task.zig").settle_and_free;
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

fn fallible(v: u32) !u32 {
    if (v == 0) return error.Zero;
    return v * 10;
}
zfn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
zfn comp(v: u32) u32 {
    const a = fallible(v) catch 0;
    zcall leaf(a);
    return a + g; // v=5: a=50, g=50 -> 100
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{5});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 100) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
