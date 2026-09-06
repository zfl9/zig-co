// plant loop_switch取证形v2：switch作while裸体＋臂内标号continue＋同臂挂起。
// 目标：逼出loop_switch_br tag（switch为loop直属体＋merges非空）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(k: u32) u32 {
    var i: u32 = 0;
    outer: while (i < 3) : (i += 1) switch (k) {
        1 => {
            _ = @yield();
            if (i >= 100) continue :outer;
        },
        else => {},
    };
    return i;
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
            if (rv != 3) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
