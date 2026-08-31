const std = @import("std");
// B3: plain 回调跨挂起（P2）
// z_fn 内 const cb = S.f 绑定后 @yield 再调用，验证函数指针/容器方法跨段帧槽。
const S = struct {
    fn add(a: u32, b: u32) u32 { return a + b; }
};
z_fn worker() u32 {
    const cb = S.add;
    const x: u32 = 3;
    @yield();
    return cb(x, 4);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), worker, .{});
    while (@resume(rt) == 0) {}
    if (rt.result != 7) @panic("callback cross fail");
}
