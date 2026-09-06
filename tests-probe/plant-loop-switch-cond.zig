// plant loop_switch条件形：switch作while条件＋标号continue＋臂内挂起。
// 目标：取证Sema是否落loop_switch_br（has_any_continues需switch为loop直属操作数）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(k: u32) u32 {
    var i: u32 = 0;
    outer: while (switch (k) {
        1 => blk: {
            if (i >= 3) break :blk false;
            _ = @yield();
            break :blk true;
        },
        else => i < 3,
    }) : (i += 1) {
        continue :outer;
    }
    return i * 100;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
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
            if (rv != 300) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
