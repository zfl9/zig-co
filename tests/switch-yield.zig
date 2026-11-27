// Boundary survey bnd-switch-yield: one zcall per switch arm, used across segments.
// Expect (flatten status quo): REJECT (switch_br lands in the deny-list, whole-function TODO).
// Target (keep-body): PASS, RUN=0 (with k=1 done payload == 1010, hand-computed, pending run verification).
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
    g += 1000;
}
zfn comp(k: u32) u32 {
    switch (k) {
        0 => zcall leaf(1),
        1 => zcall leaf(10),
        else => zcall leaf(100),
    }
    return g; // k=1: g=10->1010
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{1});
    defer settle_and_free(t, alloc);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1010) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
