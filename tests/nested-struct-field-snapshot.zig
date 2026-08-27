const std = @import("std");
// V71 转正：多级 field_val 链（s.inner.x）快照读跨挂起 + 定义与挂起间
// 用户写 s.inner.x=9——快照语义：v = 定义时刻 5。V69 曾保守拒（"未提升
// 嵌套 struct 暂不支持"）；V71 识别臂 field_val 递归逐层查字段类型
// （Outer.inner → Inner.x）提升生效。

// V69 探针转正：多级 field_val 链（s.inner.x）的快照读跨挂起，且定义与
// 挂起之间有用户写 —— 期望编译期优雅拒绝（snapshot violation）。
// 未提升的具名嵌套 struct 暂不支持提升路径（字段链声明期解析不全），
// 保守拒绝是正确终态（绝不静默错值 9009/5009 不符形态）。
const Inner = struct { x: u32, y: u32 };
const Outer = struct { inner: Inner, tag: u32 };

z_fn job() u32 {
    var s = Outer{ .inner = .{ .x = 5, .y = 3 }, .tag = 1 };
    const v = s.inner.x;
    s.inner.x = 9;
    @yield();
    return v * 1000 + s.inner.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const expected: u32 = 5009;
    if (rt.result != expected) {
        std.debug.print("FAIL nested-struct-field-snapshot: got {d} want 5009\n", .{rt.result});
        return error.SnapshotViolation;
    }
    std.debug.print("ok nested-struct-field-snapshot: {d}\n", .{rt.result});
}
