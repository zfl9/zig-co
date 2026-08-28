// 【tests-bug】重放重算测绘 A3（实锤）：`const b=x<10; x=50;` → got 5
// want 2（比较 bin_op 也重算）。bool 值绑定同样受害。
const std = @import("std");
// 【重放重算测绘 A3】比较 bin_op：const b = x < 10; x 后写 50。
// 语义期望 2（b=true 快照）；重算路径则 5。
z_fn job() u32 {
    var x: u32 = 1;
    const b = x < 10;
    x = 50;
    @yield();
    return if (b) 2 else 5;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 2) {
        std.debug.print("FAIL replay-cmp: got {d} want 2\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok replay-cmp: {d}\n", .{got});
}
