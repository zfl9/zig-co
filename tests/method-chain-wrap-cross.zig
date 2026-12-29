// A method-chain intermediate across a suspend without ArenaAllocator: `w.get()` returns
// `mem.Allocator` by value, and Sema materializes the temporary as an alloca + store + load in the
// suspending body. Expect 42 (5 + 37).
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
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
    @yield();
    const b = try w.get().alloc(u32, 4);
    defer w.get().free(b);
    b[0] = 37;
    return a[0] + b[0];
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{heap.allocator()});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = try task.state.done;
    if (got != 42) return error.Bad;
    std.debug.print("ok method-chain-wrap-cross: {d}\n", .{got});
}
