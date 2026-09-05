// T7b-2b z_call(0) 实参引用 pre0（segs[0]）def：首个 z_call 的紧前段是 pre0，
// 只在 db0（label 0 首驱链）clone。resume_0 链（label 1）重调 z_call(0) 时 pre0
// 不执行 → 实参走子帧 param 槽 load 回传（= 首驱存值）。
// 数值推演：g=100 → pre0: p=101 → leafC(p) 首: g=201 yield →
// leafC 尾: g=301 done（resume_0 重调传槽值 101：201-100=101 ✓ 但重调值不用）。
// 期望：链接成功，RUN=0。
const std = @import("std");

pub const ztask_meta = struct {
    pub const ResumeArg = struct {};
};

var g: u32 = 0;

z_fn leafC(v: u32) void {
    g = g + v;
    _ = @yield();
    g = g + 100;
}

z_fn comp() void {
    const p = g + 1; // pre0 def
    z_call leafC(p); // 实参指 pre0
    g = g + 1; // tail
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    g = 100;
    const t = try @spawn(gpa.allocator(), comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded1,
    }
    if (g != 201) return error.WrongSeg1; // 100+101
    @resume(t, .{});
    switch (t.state) {
        .done => {},
        else => return error.NotDone,
    }
    if (g != 302) return error.WrongSeg2; // 201+100=301 → tail +1 = 302
}
