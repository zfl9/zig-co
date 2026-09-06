// 1b-5a 先行·while(true) 最小形：loop_body 直挂单 z_call＋迭代上限早退（k 帧化已验）。
// 期望：PASS（k=2：首入直跑两次 z_call（yield×2）后 done，g==2）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = void; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() void {
    var k: u32 = 0;
    while (true) {
        if (k >= 2) break;
        z_call leaf(1);
        k += 1;
    }
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    @resume(t, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 2) return error.BadG;
}
