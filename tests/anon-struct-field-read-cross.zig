const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Anonymous struct across a suspend (graduated after the Air-concrete collection pass):
// var s = struct{...}{...}; the alloc type inferred at the resolve point is already known (a complete
// anonymous struct type) -> it enters the frame -> cross-segment field snapshot reads/writes work.
// Expect 5009 (v=5 snapshot + s.x=9).
// The old design (guessing the type from ZIR at declaration time) could not solve anonymous structs
// (zirTypeInstLazy returns null for an extended struct_decl) -> graceful reject; the two-pass
// architecture removed that limit.
zfn job() u32 {
    var s = struct { x: u32, y: u32 }{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    _ = @yield();
    return v * 1000 + s.x;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    std.debug.print("ok: {d}\n", .{task.state.done});
    if (task.state.done != 5009) {
        std.debug.print("FAIL anon-struct-field-read-cross: got {d} want 5009\n", .{task.state.done});
        return error.SnapshotViolation;
    }
}
