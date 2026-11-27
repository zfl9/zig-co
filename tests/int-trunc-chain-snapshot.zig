const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// @truncate value-transform chain snapshot: an explicit-type const v binds @truncate(big)=9,
// big is then written 0 and a suspend follows -- v must keep the snapshot value 9 from binding time
// (the value enters its spill slot).
// History: before the fix the trunc chain neither spilled nor blocked it -> segment 1 replay read the
// already-written big=0
// (a silent wrong value) and could even crash during collection; the snapshot is correct after the fix.
zfn job() u32 {
    var big: u64 = 0x1_0000_0009;
    const v: u32 = @truncate(big);
    big = 0;
    _ = @yield();
    const result = v;
    if (result != 9) @panic("trunc chain snapshot violated");
    return result;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 9) return error.WrongResult;
}
