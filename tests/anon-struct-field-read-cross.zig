const std = @import("std");
// 匿名 struct 跨挂起（C2 探测趟 Air-concrete 收集后转正）：
// var s = struct{...}{...} 推断 alloc 的类型在 resolve 点已知（匿名 struct
// 完整类型）→ 入帧 → 跨段字段快照读/写正常。期望 5009（v=5 快照 + s.x=9）。
// 旧设计（声明期 ZIR 猜型）解不了匿名 struct（zirTypeInstLazy 对 extended
// struct_decl 返回 null）→ 优雅拒绝；探测趟两趟架构消除了该限制。
z_fn job() u32 {
    var s = struct { x: u32, y: u32 }{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    return v * 1000 + s.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
    if (rt.result != 5009) {
        std.debug.print("FAIL anon-struct-field-read-cross: got {d} want 5009\n", .{rt.result});
        return error.SnapshotViolation;
    }
}
