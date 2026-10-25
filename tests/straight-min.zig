// plant-ok minimal ring: a single straight-line suspend plus zero spill (a global variable, no
// cross-suspend SSA).
// Expect: PASS, RUN=0 (g: 1 -> 11; done after one yield).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
var g: u32 = 0;

z_fn leaf() void {
    g = g + 1;
    _ = @yield();
    g = g + 10;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 1) return error.WrongSeg1;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 11) return error.BadVal;
}
