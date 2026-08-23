// 深组合: 错误联合 + @cancel
const std = @import("std");

z_fn canc(id: u32) anyerror!u32 {
    @yield();
    if (@task().canceled) return error.Canceled;
    return id * 2;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, canc, .{4});
    @cancel(rt);
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    // 取消后恢复: actor 自查 canceled → return error.Canceled(完成, 信号 1)
    if (s1 != 1) @panic("cancel sig s1 != 1");
    if (s2 != 1) @panic("cancel sig s2 != 1");
    if (rt.result) |_| {
        @panic("cancel: expected error");
    } else |e| {
        if (e != error.Canceled) @panic("cancel: wrong error");
    }
}