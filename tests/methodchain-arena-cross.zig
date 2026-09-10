// Graduated (V83): promotion of method-chain intermediate values (arena.allocator() as the obj of alloc;
// across a suspend the ref reload re-referenced a dead value from an old segment, so the scan now
// promotes method-chain intermediates, field_call)
// plus generic method ret_ty instantiation (zGenericMethodRetTy) now yields 42.
const std = @import("std");
// std.heap.ArenaAllocator across a suspend with two allocations (the arena state crosses segments).
// Expect: 42 (5+37).
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var arena = std.heap.ArenaAllocator.init(alloc2);
    defer arena.deinit();
    const a = try arena.allocator().alloc(u32, 4);
    a[0] = 5;
    @yield();
    const b = try arena.allocator().alloc(u32, 4);
    b[0] = 37;
    return a[0] + b[0];
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL arena-alloc-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok arena-alloc-cross: {d}\n", .{got});
}
