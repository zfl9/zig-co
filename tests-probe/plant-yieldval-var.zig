// plant yield值物化·嵌套var形：臂内 `v = @yield()` 存内存var，块外读内存。
// 期望：PASS，RUN=0（resume(41) → v==41 → return 46）。
// 语义：未悬挂路径读 undefined 初值＝用户自有语义，无新语义；store 在臂内 R 区。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(n: u32) u32 {
    var v: u32 = 0;
    if (n > 0) {
        v = @yield();
    }
    return v + n;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, leaf, .{5});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, 41);
    switch (t.state) {
        .done => |rv| {
            if (rv != 46) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
