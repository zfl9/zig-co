const std = @import("std");
// 多任务交错驱动(事件循环核心场景): 两个独立 root 帧交替 resume,
// 各自挂起/完成互不干扰(children 槽/帧状态隔离)。
// z_spawn 消耗每个任务的首次挂起; 信号序列:
//   resume ra: a 第2挂起(0) → 'a'; resume rb: b 恢复→完成(1) → 'c';
//   resume ra: a 恢复→完成(1) → 'b'。
// out = 'a'+0 'b'+1 'a'+1 = "acb"
z_fn task_a() u32 {
    @yield();
    @yield();
    return 10;
}
z_fn task_b() u32 {
    @yield();
    return 20;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const ra = try @spawn(alloc, task_a, .{});
    const rb = try @spawn(alloc, task_b, .{});
    var out: [8]u8 = undefined;
    var n: usize = 0;
    var sa: u8 = 0;
    var sb: u8 = 0;
    while (true) {
        if (sa != 1) {
            sa = @resume(ra);
            out[n] = 'a' + sa;
            n += 1;
        }
        if (sb != 1) {
            sb = @resume(rb);
            out[n] = 'b' + sb;
            n += 1;
        }
        if (sa == 1 and sb == 1) break;
    }
    std.debug.print("t:{s}\n", .{out[0..n]});
    if (ra.result != 10) @panic("value mismatch");
    if (rb.result != 20) @panic("value mismatch");
}
