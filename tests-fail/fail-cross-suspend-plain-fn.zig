const std = @import("std");
// expect-fail(坑 48): 普通函数(非 z_call)调用结果 const 绑定后跨挂起使用
// 应报错——该值无帧槽, 重放路径无法恢复(此前 x86_64 后端崩溃:
// add_with_overflow 的 select@genSetReg unreachable)
fn helper(x: u32) u32 {
    return x * 3;
}
z_fn worker() u32 {
    const a = helper(4);
    @yield();
    const b = helper(a + 1);
    return a + b;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, worker, .{});
    _ = @resume(rt);
    _ = @resume(rt);
}