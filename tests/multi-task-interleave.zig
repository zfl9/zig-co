const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
// Multiple tasks driven interleaved (the core event-loop scenario): two independent root frames
// resume alternately,
// each suspending and completing without interfering with the other (children slots and frame state
// are isolated).
// @spawn consumes each task's first suspend; the signal sequence:
//   resume t_a: a's second suspend (0) -> 'a'; resume t_b: b resumes -> done (1) -> 'c';
//   resume t_a: a resumes -> done (1) -> 'b'.
// out = 'a'+0 'b'+1 'a'+1 = "acb"
zfn task_a() u32 {
    @yield();
    @yield();
    return 10;
}
zfn task_b() u32 {
    @yield();
    return 20;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const t_a = try @spawn(alloc, task_a, .{});
    defer t_a.free(alloc);
    const t_b = try @spawn(alloc, task_b, .{});
    defer t_b.free(alloc);
    // NOTE: interleaved driving via done-flags (resume signals are gone); the completion
    // order is recorded on done-transitions, reproducing the original "acb" trace.
    var out: [8]u8 = undefined;
    var n: usize = 0;
    var done_a = false;
    var done_b = false;
    while (!done_a or !done_b) {
        if (!done_a) {
            if (t_a.state == .yielded) @resume(t_a, {});
            if (t_a.state == .done) {
                out[n] = 'b';
                done_a = true;
            } else {
                out[n] = 'a';
            }
            n += 1;
        }
        if (!done_b) {
            if (t_b.state == .yielded) @resume(t_b, {});
            if (t_b.state == .done) {
                out[n] = 'c';
                done_b = true;
            } else {
                out[n] = 'b';
            }
            n += 1;
        }
    }
    std.debug.print("t:{s}\n", .{out[0..n]});
    if (t_a.state.done != 10) return error.ValueMismatchA;
    if (t_b.state.done != 20) return error.ValueMismatchB;
}
