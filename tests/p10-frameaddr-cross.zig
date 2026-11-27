// [tests-bug] @frameAddress() across a suspend -> compiler panic (reached unreachable code).
// Symptom: `const a = @frameAddress(); @yield(); _ = a;` aborts with SIGABRT at compile time. The
// frame address
//       interacts directly with the zfn frame allocation mechanism (the task frame is on the heap
//       and its address should be
//       stable after re-entry) -> Sema-time frame type synthesis or the Air path does not expect
//       frame_addr. Next step: capture the stack to locate it.
// Expected end state: the normal 1 (or a semantic design: document the frame address semantics).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Probe: @frameAddress() across a suspend -- the zfn frame lives on the heap, so the address
// should be stable after replay.
// Expect: the normal 1.
zfn job() u32 {
    var a: usize = @frameAddress();
    _ = @yield();
    _ = &a; // address-taking suppresses the never-mutated lint (the address is read across a segment)
    if (a == 0) return 2;
    return 1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 1) {
        std.debug.print("FAIL p10-frameaddr-cross: got {d} want 1\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p10-frameaddr-cross: {d}\n", .{got});
}
