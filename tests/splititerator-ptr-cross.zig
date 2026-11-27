// Graduated (V83): the validate_const snapshot chain supports a field_call root (the chain root of
// it.next().? is
// field_call(next), whose return type comes from fieldCallRetTy) plus a frame-slot load derivation
// exemption (is_frame_derived) now yields 16.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// A std.mem.splitScalar iterator across a suspend (the iterator state machine = slice plus index
// across segments).
// Expect: 16 (1*10 + 1("d") + 1*5).
zfn job() u32 {
    const text = "a,b,c,d,e";
    var it = std.mem.splitScalar(u8, text, ',');
    const first = it.next().?;
    _ = it.next();
    _ = it.next();
    _ = @yield();
    const nxt = it.next().?;
    var n: u32 = 0;
    while (it.next()) |_| {
        n += 1;
    }
    return @intCast(first.len * 10 + nxt.len + n * 5);
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 16) {
        std.debug.print("FAIL split-iterator-cross: got {d} want 16\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok split-iterator-cross: {d}\n", .{got});
}
