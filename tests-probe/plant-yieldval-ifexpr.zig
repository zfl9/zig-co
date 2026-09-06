// plant yield值物化·if表达式形：臂内yield值经br-operand出臂，容器结果块外用。
// 期望：PASS，RUN=0（resume(41) → v==41 → return 42）。
// 结构：br用点在臂内（R区✓）；块外用的是容器结果（普通标量spill✓），无垃圾可读。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = u32; };

z_fn leaf(n: u32) u32 {
    const v = if (n > 0) @yield() else 0;
    return v + 1;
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
            if (rv != 42) return error.BadVal;
        },
        else => return error.NotDone,
    }
}
