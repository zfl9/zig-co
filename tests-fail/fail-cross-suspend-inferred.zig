const std = @import("std");
// expect-fail(坑 47 验证): 推断类型 var 绑定 z_call 结果后跨挂起使用
// 应报错(推断类型不进帧, 重放读垃圾)——当前疑似失效(编译通过), 修复前
// 此测试标记矩阵失败
z_fn leaf() u32 {
    @yield();
    return 5;
}
z_fn worker() u32 {
    var a = z_call leaf();
    a += 1;
    @yield();
    return a;
}
pub fn main() void {
    var rt = z_spawn worker();
    _ = @resume(rt);
    _ = @resume(rt);
}
