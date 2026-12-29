// A `while` loop with an ordinary function call inside a zfn; the loop-head pre-scan recognizes
// only the zcall modifier, so an ordinary call does not trigger loop-head refresh injection.
// One suspend per iteration keeps the loop itself the subject. Sum of ordinary_fn(0..2) = 6.

const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
fn ordinary_fn(v: u32) u32 {
    return v + 1;
}
zfn mid(n: u32) u32 {
    var sum: u32 = 0;
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        sum += ordinary_fn(i);
        // A zfn body wants a z element; one suspend per iteration keeps the loop itself the
        // subject (loop + ordinary call inside a zfn).
        @yield();
    }
    return sum;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, mid, .{3});
    defer task.free(alloc);
    // No yield: already done if it compiles (re-driving done is UB).
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 6) return error.Bad;
}
