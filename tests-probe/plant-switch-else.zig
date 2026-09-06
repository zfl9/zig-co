// plant switch-else挂起形：else臂内挂起（void yield），case直通。
// 期望：PASS，RUN=0（k=9→挂起→resume→done(101),g=100；k=1→直通done(11),g=10）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };
var g: u32 = 0;

z_fn leaf(k: u32) u32 {
    switch (k) {
        1 => {
            g = 10;
        },
        else => {
            _ = @yield();
            g = 100;
        },
    }
    return g + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{9});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 101) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 100) return error.BadG;
    const t2 = try @spawn(alloc, leaf, .{1});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 11) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
    if (g != 10) return error.BadG2;
}
