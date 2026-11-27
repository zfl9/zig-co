// V62: method-call receiver refreshed across segments -- the bound_arg of `c.bump(zcall leaf(5))`
// is resolved early at zirCall time (before the suspend); replay on resume re-resolves
// obj_ptr with a refreshed inst_map (Ref -> Index needs toIndex() minus the ref_start_index offset)
// and replays fieldCallBind.
// It also covers F5 struct_init_empty static type inference: var c = C{} is promoted into the frame.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
zfn leaf(v: u32) u32 {
    _ = @yield();
    return v;
}
const C = struct {
    n: u32 = 0,
    fn bump(self: *C, x: u32) u32 {
        self.n += x;
        return self.n;
    }
};
zfn worker() u32 {
    var c = C{};
    const r1 = c.bump(zcall leaf(5));
    return r1;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    if (task.state.done != 5) return error.Want5;
}
