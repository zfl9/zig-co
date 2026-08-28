// 【V77】StringHashMap 跨挂起（根治）：容器在帧槽 + 挂起/恢复后方法
// 调用。根因同 container-readonly（挂起 store 寄存器化）——V77
// z_store_index 内存形态化根治。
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
