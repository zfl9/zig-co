// A suspend-free middle level over a leaf that yields twice: the middle level takes its z element
// from zcall, which connects to the leaf without suspending itself. Expect done == 8 after two
// resumes.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
zfn leaf(v: u32) u32 {
    @yield();
    @yield();
    return v * 2;
}
zfn mid(v: u32) u32 {
    // The point of this case: a middle level with no yield of its own. A body must contain a
    // z element, and a zcall satisfies it, so the middle level stays suspend-free while the
    // leaf below it suspends twice.
    return zcall leaf(v) + 1;
}
zfn root(v: u32) u32 {
    const b = zcall mid(v);
    return b + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, root, .{3});
    defer task.free(alloc);
    // Only the leaf suspends: two resumes, the middle and top levels just re-drive.
    var n: u32 = 0;
    while (task.state == .yielded) {
        @resume(task, {});
        n += 1;
    }
    std.debug.print("resumes={d}\n", .{n});
    if (n != 2) return error.ExpectedTwoResumes;
    if (task.state.done != 8) return error.ValueMismatch;
}
