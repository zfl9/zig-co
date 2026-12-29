// A generic instance method call (`Wrap(u32).get()`) bound to a const across a suspend; method
// return-type inference must resolve the instance namespace. Expect 6.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
fn Wrap(comptime T: type) type {
    return struct {
        v: T,
        fn get(self: @This()) T {
            return self.v;
        }
    };
}
zfn job() u32 {
    const w: Wrap(u32) = .{ .v = 5 };
    const x = w.get();
    @yield();
    return x + 1;
}
pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const task = try @spawn(heap.allocator(), job, .{});
    defer task.free(heap.allocator());
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = task.state.done;
    if (got != 6) {
        std.debug.print("FAIL generic-method-const-bind-cross: got {d} want 6\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok generic-method-const-bind-cross: {d}\n", .{got});
}
