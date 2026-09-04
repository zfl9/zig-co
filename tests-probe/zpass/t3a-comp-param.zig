// T3a compositor 带用户参数：comp(x) → z_call leaf(x)；leaf 参数写全局副作用验证链完整。
// 可观测：done 后全局 g == 42（参数链 comp frame → leaf frame 完整）。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leaf(a: u32) void {
    g = a + 1;
    _ = @yield();
    g = a + 2;
}

z_fn comp(x: u32) void {
    z_call leaf(x);
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{ @as(u32, 41) });
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    if (g != 42) return error.ParamLost;
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 43) return error.ParamLost2;
}
