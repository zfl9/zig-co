// plant switch value shape: a switch-expression case arm yields a value out through br, used
// outside the container result block.
// Expect: PASS, RUN=0 (k=1 -> resume(41) -> v=41 -> 42; k=2 -> v=0 -> 1).
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = u32;
};

z_fn leaf(k: u32) u32 {
    const v = switch (k) {
        1 => @yield(),
        else => 0,
    };
    return v + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{1});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 41);
    switch (t.state) {
        .done => |rv| {
            if (rv != 42) return error.BadVal;
        },
        else => return error.NotDone,
    }
    const t2 = try @spawn(alloc, leaf, .{2});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 1) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
}
