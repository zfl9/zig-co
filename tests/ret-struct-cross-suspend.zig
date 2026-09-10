const std = @import("std");
// V72 graduated: a z_fn returns a struct value (a composite return value across a suspend) -- a
// local Pair crosses the suspend
// and its field values are assembled correctly for the return; main destructures and asserts.
const Pair = struct { a: u32, b: u32 };
z_fn job() Pair {
    var p = Pair{ .a = 3, .b = 4 };
    const save = p.a;
    @yield();
    p.a = 30;
    return Pair{ .a = save, .b = p.b };
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result.a != 3 or rt.result.b != 4) {
        std.debug.print("FAIL p02: got {any}\n", .{rt.result}); return error.SnapshotViolation;
    }
    std.debug.print("ok p02: {d},{d}\n", .{ rt.result.a, rt.result.b });
}
