const std = @import("std");
const Heap = @import("lib/Heap.zig");
// `try` over a zcall whose callee is a compositor: leaf yields then returns 41, compositor_child
// adds 1, and root forwards 42.
pub const ZContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = void;
};

const E = error{Deep};

var got: u32 = 0;

zfn leaf() E!u32 {
    @yield();
    return 41;
}

zfn compositor_child() E!u32 {
    const v = try zcall leaf();
    return v + 1;
}

zfn root() anyerror!u32 {
    const v = try zcall compositor_child();
    got = v;
    return v;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, root, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .done) return error.WantDone;
    const res = task.state.done catch return error.Want42Done;
    if (res != 42) return error.Want42Done;
    if (got != 42) return error.Want42Got;
    std.debug.print("ok zcall-try-of-compositor got={d}\n", .{got});
}
