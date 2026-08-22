const std = @import("std");
// mix12d 家族回归固化（v48 循环头刷新根治）：两任务交替、循环内
// z_call + @yield + z_fn 内 debug.print（打印改变栈形态——锁定的
// "循环头保留槽被 lockStderrWriter 污染"场景）。期望 ra=rb=465。
z_fn leaf(v: u32) u32 {
    @yield();
    return v;
}
z_fn worker(n: u32) u32 {
    var i: u32 = 0;
    var acc: u32 = 0;
    while (i < n) : (i += 1) {
        const r = z_call leaf(i + 1);
        @yield();
        acc += r;
        std.debug.print("w i={d} acc={d}\n", .{ i, acc });
    }
    return acc;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const n: u32 = 30;
    const ra = try @spawn(alloc, worker, .{n});
    const rb = try @spawn(alloc, worker, .{n});
    var sa: u8 = 0;
    var sb: u8 = 0;
    var round: usize = 0;
    while (sa != 1 or sb != 1) {
        if (sa != 1) sa = @resume(ra);
        if (sb != 1) sb = @resume(rb);
        round += 1;
        if (round > 200) @panic("too many rounds");
    }
    if (ra.result != 465 or rb.result != 465) @panic("value mismatch");
    std.debug.print("ra={d} rb={d}\n", .{ ra.result, rb.result });
}