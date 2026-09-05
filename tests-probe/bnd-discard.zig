// 边界普查 bnd-discard：非 void z_call 结果丢弃（_ =），挂起语义必须保留。
// 结论（2026-09-05 跑验）：PASS——无 use 的 marker 照常合成 drive（副作用 g==21 发生），
// done payload == 21（手算值跑验确认）。keep-body split 时无 use 点仍须切分（只为挂起）。
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };
var g: u32 = 0;

z_fn child(v: u32) u32 {
    g += v;
    _ = @yield();
    return v * 2;
}
z_fn comp() u32 {
    _ = z_call child(21);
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
            if (v != 21) return error.BadRes;
        },
        else => return error.NotDone,
    }
}
