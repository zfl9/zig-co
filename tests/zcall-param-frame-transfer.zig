// A direct `zcall` transfers its user parameters through the child frame: the caller stores them
// into the child frame's parameter section before the continuation label, and the callee's prologue reads
// them back from there. The call itself carries only the ABI's hidden triple (task, frame, result),
// so the caller must not reload the stored values to fill argument positions after the label. The
// `zcall-frame-transfer` gate asserts that shape on this case's pre-optimization IR, and the value
// below proves the frame transfer survives the callee's suspension.
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn callee(a: u32, b: u32, c: u32) u32 {
    _ = @yield();
    return a * 100 + b * 10 + c;
}

zfn caller(a: u32, b: u32, c: u32) u32 {
    return zcall callee(a, b, c);
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, caller, .{ 1, 2, 3 });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 123) return error.Want123;
}
