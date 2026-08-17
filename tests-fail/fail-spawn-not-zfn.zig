const std = @import("std");
// expect-fail: z_spawn 目标必须是 z_fn(普通函数无帧类型)
fn plain() void {}
pub fn main() void {
    var rt = z_spawn plain();
    _ = rt;
}
