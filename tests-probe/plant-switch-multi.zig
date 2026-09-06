// plant switch双臂挂起形：两case臂各一挂起点（同owner二次splice，重建须不互串）。
// 期望：PASS，RUN=0（k=1→11；k=2→21；k=3→直通31）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };
var g: u32 = 0;

z_fn leaf(k: u32) u32 {
    switch (k) {
        1 => {
            _ = @yield();
            g = 10;
        },
        2 => {
            _ = @yield();
            g = 20;
        },
        else => {
            g = 30;
        },
    }
    return g + 1;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{1});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 11) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 10) return error.BadG;
    const t2 = try @spawn(alloc, leaf, .{2});
    switch (t2.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t2, 0);
    switch (t2.state) {
        .done => |rv| {
            if (rv != 21) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
    if (g != 20) return error.BadG2;
    const t3 = try @spawn(alloc, leaf, .{3});
    switch (t3.state) {
        .done => |rv| {
            if (rv != 31) return error.BadVal3;
        },
        else => return error.NotDone3,
    }
    if (g != 30) return error.BadG3;
}
