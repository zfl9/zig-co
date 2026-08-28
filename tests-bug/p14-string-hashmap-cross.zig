// 【tests-bug】StringHashMap local 跨挂起 → 运行期段错误。
// 症状: 编译通过，运行在 `@yield();` 行 SIGSEGV（0x0 deref）。
//       std.StringHashMap（size/log2/metadata/keys/values/allocator 多字段
//       容器）在任务帧槽 + 挂起/重放后损坏；对照 std.ArrayList 同形态
//       正常（tests/arraylist-local-cross）——容器差异点（metadata []u8 +
//       keys/values 三 slice）与帧提升/重放的交互待查。下一步：比较
//       ArrayList/HashMap 在某机制上的分支差异（隐含 slice 对齐/重定位？）。
// 期望终态: 正常 42。
const std = @import("std");
// 探针：std.StringHashMap(u32) local 容器跨挂起 put/get（真实惯用法）。
// 期望：正常 42。
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var m: std.StringHashMap(u32) = .init(alloc2);
    defer m.deinit();
    try m.put("a", 40);
    @yield();
    try m.put("b", 2);
    return m.get("a").? + m.get("b").?;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL p14-string-hashmap-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p14-string-hashmap-cross: {d}\n", .{got});
}
