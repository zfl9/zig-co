const std = @import("std");
// A std.mem.tokenizeAny loop with one @yield per token (an iterator across segments xN).
// Expect: 42 (4*10+2).

z_fn job() u32 {
    const text = "  a b  c d ";
    var it = std.mem.tokenizeAny(u8, text, " ");
    var n: u32 = 0;
    while (it.next()) |_| {
        n += 1;
        @yield();
    }
    return n * 10 + 2;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    const got: u32 = rt.result;
    if (got != 42) {
        std.debug.print("FAIL tokenize-loop-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok tokenize-loop-cross: {d}\n", .{got});
}

