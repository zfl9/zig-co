// 已转正（V83）：validate_const 快照链支持 field_call 根（it.next().? 的
// 链根是 field_call(next)，用 fieldCallRetTy 推返回类型）+ 帧槽 load 派生
// 链豁免（is_frame_derived）后 16 ✓。
const std = @import("std");
// std.mem.splitScalar 迭代器跨挂起（迭代器状态机 = slice+索引 跨段）。
// 期望：16（1*10 + 1("d") + 1*5）。
z_fn job() u32 {
    const text = "a,b,c,d,e";
    var it = std.mem.splitScalar(u8, text, ',');
    const first = it.next().?;
    _ = it.next();
    _ = it.next();
    @yield();
    const nxt = it.next().?;
    var n: u32 = 0;
    while (it.next()) |_| {
        n += 1;
    }
    return @intCast(first.len * 10 + nxt.len + n * 5);
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 16) {
        std.debug.print("FAIL split-iterator-cross: got {d} want 16\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok split-iterator-cross: {d}\n", .{got});
}
