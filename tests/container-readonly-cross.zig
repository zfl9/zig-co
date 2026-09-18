// [V77] Container read-only across a suspend (root-cause fix): append before the yield, read only
// items after it.
// Root cause: the frame.index store in the suspend sequence depended on the register-form index_ptr, which a
// try/is_non_err comparison chain clobbered, so a stale value was observed -> SIGSEGV at 0. V77 added
// z_store_index (Codegen two-step addressing straight from z_arg1_slot) to fix it.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// [Crash variant] Container read-only across a suspend: append before the yield, then read only items
// (no method call). p14/nested/unmanaged crash at the yield line or the method call --
// this probe separates value saving from the method call.
// Expect: 42 (6*7).
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var list: std.ArrayListUnmanaged(u32) = .empty;
    defer list.deinit(alloc2);
    try list.append(alloc2, 6);
    _ = @yield();
    const v = list.items[0];
    return v * 7;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL container-readonly-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok container-readonly-cross: {d}\n", .{got});
}
