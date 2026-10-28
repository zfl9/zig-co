// A spawn site twelve containers deep. The pseudo-instruction search and the locate walk that names the
// spawn site's owner have to agree on the nesting envelope: a tighter locate cap declines a spawn site
// the emitter would have carried, which reads as a shape mismatch instead of a depth limit.
const std = @import("std");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
z_fn leaf(x: u32) error{OutOfMemory}!u32 {
    _ = @yield();
    return x * 10;
}
z_fn mid(gpa: std.mem.Allocator, n: u32) error{OutOfMemory}!u32 {
    const a = try z_call leaf(1);
    if (n > 0) {
        if (n > 1) {
            if (n > 2) {
                if (n > 3) {
                    if (n > 4) {
                        if (n > 5) {
                            if (n > 6) {
                                if (n > 7) {
                                    if (n > 8) {
                                        if (n > 9) {
                                            if (n > 10) {
                                                if (n > 11) {
                                                    const sub = try @spawn(gpa, leaf, .{7});
                                                    while (sub.state == .yielded) @resume(sub, .{});
                                                    const got: u32 = try sub.state.done;
                                                    return a + got + 1;
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    return 0;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, mid, .{ gpa, 12 });
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 81) {
        std.debug.print("FAIL p01: got {d} want 81\n", .{got});
        return error.ValueMismatch;
    }
    std.debug.print("ok p01: {d}\n", .{got});
}
