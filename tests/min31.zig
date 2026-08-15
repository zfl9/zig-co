const std = @import("std");
// z_self(): 当前帧指针(ztask 的 z_current)
z_fn leaf(v: u32) u32 {
    @yield();
    const me = @zSelf();
    // 帧类型有 index/canceled/params/locals/children/result 字段
    std.debug.print("leaf self={*} idx={d}\n", .{ me, me.index });
    return v + 1;
}
z_fn parent() u32 {
    const r = z_call leaf(41);
    const me = @zSelf();
    std.debug.print("parent self={*} result={d}\n", .{ me, r });
    return r;
}
pub fn main() void {
    var rt = z_spawn parent();
    const s1 = @resume(rt);
    const s2 = @resume(rt);
    std.debug.print("t:{d}{d}\n", .{ s1, s2 });
}
