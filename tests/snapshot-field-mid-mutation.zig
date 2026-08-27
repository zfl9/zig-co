const std = @import("std");
// V68 具名 struct 字段快照读跨挂起：
//   const v = s.x; s.x = 9; @yield(); return v*1000+s.x
// v 必须是定义时刻快照值（5），即使 s.x 在 yield 前被用户写为 9。
// 期望 5009（快照语义）。
//
// 历史：V67 仅覆盖 elem_val_node/load → field_val 漏网（静默错值 9009）。
// V68 zReloadZCallResults 修复 inst_map start 偏移错位后提升生效。
z_fn job() u32 {
    var s = Pair{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    const result = v * 1000 + s.x;
    if (result != 5009) @panic("snapshot violation");
    return result;
}

const Pair = struct { x: u32, y: u32 };

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
}
