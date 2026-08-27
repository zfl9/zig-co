const std = @import("std");
// V69 探针转正：optional struct unwrap 字段读（opt.?.x）的快照跨挂起，
// 定义与挂起之间有用户写 opt.?.x=9 —— 期望编译期优雅拒绝。
// optional_payload 值变换链（ty_op.operand 下钻，V69 加入守卫识别）
// 未被提升机制覆盖 → 保守拒绝（曾静默错值 9009：v 被新鲜化）。
const Pair = struct { x: u32, y: u32 };

z_fn job() u32 {
    var opt: ?Pair = Pair{ .x = 5, .y = 3 };
    const v = opt.?.x;
    opt.?.x = 9;
    @yield();
    return v * 1000 + opt.?.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
}
