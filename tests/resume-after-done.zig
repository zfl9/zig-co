const std = @import("std");
// 完成后重复 resume: z_spawn 消耗首次挂起 → s1=1(done); done 后
// 信号保持 1(ldone 重入语义, 不重启任务)
z_fn worker() u32 {
    @yield();
    return 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    const s1 = @resume(rt); // spawn 已消耗 @yield → 直接看到 done
    const s2 = @resume(rt); // 再入 → 保持 done
    const s3 = @resume(rt);
    const s4 = @resume(rt);
    std.debug.print("t:{d}{d}{d}{d}\n", .{ s1, s2, s3, s4 });
    if (rt.result != 7) @panic("value mismatch");
}
