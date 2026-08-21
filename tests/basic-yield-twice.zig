const std = @import("std");
z_fn counter(limit: u32) u32 {
    @yield();
    @yield();
    return limit * 2;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const root = try @spawn(alloc, counter, .{21});
    const s1 = @resume(root);   // 恢复 1 → 挂起在 z_yield#2 → 0
    const s2 = @resume(root);   // 恢复 2 → 完成 → 1
    const s3 = @resume(root);   // 再恢复 → 段 2 重放?→ 1(幂等完成)
    std.debug.print("s1={d} s2={d} s3={d}\n", .{ s1, s2, s3 });
    if (root.result != 42) @panic("value mismatch");
}
