// plant loop_switch真形：switch内continue回循环（Sema落loop_switch_br）。
// 期望：PASS，RUN=0（k=1→3次resume→done(30)；k=0→直通done(30)）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };
var g: u32 = 0;

z_fn leaf(k: u32) u32 {
    var i: u32 = 0;
    outer: while (i < 3) {
        switch (k) {
            1 => {
                _ = @yield();
                i += 1;
                g += 10;
                continue :outer;
            },
            else => {
                i += 1;
                g += 10;
            },
        }
    }
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, leaf, .{1});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded2,
    }
    @resume(t, 0);
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded3,
    }
    @resume(t, 0);
    switch (t.state) {
        .done => |rv| {
            if (rv != 30) return error.BadVal;
        },
        else => return error.NotDone,
    }
    if (g != 30) return error.BadG;
    g = 0;
    const t2 = try @spawn(alloc, leaf, .{0});
    switch (t2.state) {
        .done => |rv| {
            if (rv != 30) return error.BadVal2;
        },
        else => return error.NotDone2,
    }
    if (g != 30) return error.BadG2;
}
