// [tests-bug] A zfn's frame result slot type follows the return expression rather than the
// declared return type.
// Symptom: job declares `E2!u32`: the error path `return error.B` makes `task.state.done`
//       error{B}!u32 (main can unwrap it with if); the success path `return <bare value>` makes
//       `task.state.done` present as **u32** (the error union is stripped) -- the wrong value is pinned
//       down by a successful
//       cross-segment return in the test (errset-merge-cross 58 vs 42). Frame synthesis and result-slot type
//       inference do not consistently follow the declared return type.
// Expected end state: `task.state.done` is always error{B}!u32 (consistent with the anyerror control).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = E2!u32;
    pub const ResumeArg = void;
};
// [Presentation probe] The error path of an explicit error set return: how `task.state.done` presents.
// Control against zfn-error-union (anyerror), where if unwrapping works; for an explicit error set
// (E2), is it
// stripped to the payload? How is the error value encoded? -- the probe only prints, it does not
// assert (for triage evidence).
const E2 = error{B};
zfn job() E2!u32 {
    @yield();
    return error.B;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const raw = task.state.done;
    if (raw) |v| {
        std.debug.print(
            "errset-error-path: BUG payload={d} type={s} (should take the error path)\n",
            .{ v, @typeName(E2!u32) },
        );
        return error.SnapshotViolation;
    } else |e| {
        std.debug.print("ok errset-error-path: err={s} type={s}\n", .{ @errorName(e), @typeName(E2!u32) });
    }
}
