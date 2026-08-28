// 【V77】容器只读跨挂起（根治）：yield 前 append、yield 后只读 items。
// 根因：挂起序列的 frame.index store 依赖寄存器形态 index_ptr，被
// try/is_non_err 比较链 clobber 后观察残留值 → SIGSEGV@0。V77 新增
// z_store_index（Codegen 从 z_arg1_slot 两步寻址直写）根治。
const std = @import("std");
// 【崩点变体】容器只读跨挂起：yield 前 append，yield 后**只读 items
// （不调方法）**。p14/nested/unmanaged 崩在 yield 行或方法调用——
// 本探针区分值保存 vs 方法调用。
// 期望：42（6*7）。
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var list: std.ArrayListUnmanaged(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, 6);
    @yield();
    const v = list.items[0];
    return v * 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL container-readonly-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok container-readonly-cross: {d}\n", .{got});
}
