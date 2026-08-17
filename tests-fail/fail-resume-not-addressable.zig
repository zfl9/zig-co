const std = @import("std");
// expect-fail: @resume/@cancel 参数必须是可寻址帧(var 绑定或指针),
// 临时值(z_spawn 直接结果)不可寻址
z_fn worker() void {
    @yield();
}
pub fn main() void {
    _ = @resume(z_spawn worker());
}
