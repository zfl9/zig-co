// 【V77】StringHashMapUnmanaged 跨挂起（根治）：yield 前后各 put。
// 根因同 container-readonly——V77 z_store_index 根治。
const std = @import("std");
// StringHashMapUnmanaged 跨挂起 put/get（对照 p14 managed 崩）。
// 期望：42。
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var m: std.StringHashMapUnmanaged(u32) = .empty;
    defer m.deinit(alloc2);
    try m.put(alloc2, "a", 40);
    @yield();
    try m.put(alloc2, "b", 2);
    return m.get("a").? + m.get("b").?;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL unmanaged-hashmap-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok unmanaged-hashmap-cross: {d}\n", .{got});
}
