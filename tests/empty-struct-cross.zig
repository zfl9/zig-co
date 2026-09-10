const std = @import("std");
// An empty struct value returned across a suspend (a zero-sized type).
// Expect: the equality assertion passes.
const Emp = struct {};
z_fn job() Emp {
    const e: Emp = .{};
    @yield();
    return e;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    if (@sizeOf(@TypeOf(rt.result)) != 0) return error.SnapshotViolation;
    std.debug.print("ok empty-struct-cross\n", .{});
}
