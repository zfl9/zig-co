// 边界普查 bnd-errdefer-plain：errdefer 在场但不触发＋ z_call 共存。
// 结论（2026-09-05 跑验）：PASS（无错误路径时 errdefer 零残留，g==1 证明未误跑）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn leaf(v: u32) void {
    g += v;
    _ = @yield();
}
z_fn comp() u32 {
    errdefer g += 5000;
    z_call leaf(1);
    return g;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    g = 0;
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    switch (t.state) {
        .done => |v| {
            if (v != 1) return error.BadRes;
            if (g != 1) return error.ErrdeferRan;
        },
        else => return error.NotDone,
    }
}
