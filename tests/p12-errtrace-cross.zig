// [tests-bug] @errorReturnTrace() across a suspend -> compiler panic (reached unreachable code).
// Symptom: `const t = @errorReturnTrace(); @yield(); return if (t==null) 5 else 6;`
//       aborts with SIGABRT at compile time (reached unreachable code, the same as p06/p10 --
//       likely the same kind of
//       unhandled Air/tag branch). Next step: capture the stack; if all three share a crash site,
//       fix them together.
// Expected end state: the normal 5 (no error context returns null).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: @errorReturnTrace() across a suspend (no error context -> null).
// Expect: 5 (the trace state is a consistent snapshot across segments).
zfn job() u32 {
    var t: ?*std.builtin.StackTrace = @errorReturnTrace();
    _ = &t; // address-taking suppresses the never-mutated lint
    const first = t == null;
    _ = @yield();
    var t2: ?*std.builtin.StackTrace = @errorReturnTrace();
    _ = &t2;
    const second = t2 == null;
    // Cross-segment consistency: the trace state is the same before and after the suspend (each its
    // own snapshot) -> 5; drift -> 6.
    return if (first == second) 5 else 6;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 5) {
        std.debug.print("FAIL p12-errtrace-cross: got {d} want 5\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p12-errtrace-cross: {d}\n", .{got});
}
