// [tests-bug] @atomicLoad across a suspend -> compiler panic (reached unreachable code).
// Symptom: inside a zfn, `const v = @atomicLoad(u32, &g, .monotonic); @yield(); return v+1;`
//       aborts at compile time with SIGABRT "Panicked while dumping inner panic stack: reached
//       unreachable code" (the probe matrix reports CRASH). The atomic read's Air tag (atomic_load)
//       or a cross-segment guard/replay chain has an unhandled branch. Next step: instrument to
//       capture the panic stack and check
//       whether the tag switch in zReloadZCallResults / the snapshot guard covers atomic_load.
// V74 rewrite (var explicit-type spill): expect 42/6.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
// Probe: @atomicLoad of a global u32 across a suspend.
// Expect: the normal 6.
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
var g: u32 = 5;
zfn job() u32 {
    var v: u32 = @atomicLoad(u32, &g, .monotonic);
    _ = @yield();
    v += 1;
    return v;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL p06-atomic-load-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p06-atomic-load-cross: {d}\n", .{got});
}
