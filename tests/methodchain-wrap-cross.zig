// Boundary survey: method-chain intermediate across a suspend (the arena-cross theme without
// std.heap.ArenaAllocator, so a failure isolates the frame-slot rule itself). `w.get()` returns
// mem.Allocator by value; Sema materializes that temporary as an alloca + store + load pair, which
// puts a by-value struct def in the same body as the suspend. The narrow gate and the spill record
// must visit only real body members: Sema's append-only instruction table keeps superseded slots
// alive with stale Data, and a flat scan that trusted such a slot fabricated a reference from it
// (the original shape was refused here with "user pos missing").
// Expect: link succeeds, RUN=0 (done payload == 42).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
const Wrap = struct {
    alloc: std.mem.Allocator,
    fn get(self: *Wrap) std.mem.Allocator {
        return self.alloc;
    }
};
zfn job(alloc: std.mem.Allocator) error{OutOfMemory}!u32 {
    var w = Wrap{ .alloc = alloc };
    const a = try w.get().alloc(u32, 4);
    defer w.get().free(a);
    a[0] = 5;
    _ = @yield();
    const b = try w.get().alloc(u32, 4);
    defer w.get().free(b);
    b[0] = 37;
    return a[0] + b[0];
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = try task.state.done;
    if (got != 42) return error.Bad;
    std.debug.print("ok methodchain-wrap-cross: {d}\n", .{got});
}
