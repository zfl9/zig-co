// A spawn site twelve containers deep. The z instruction search and the locate walk that names the
// spawn site's owner have to agree on the nesting envelope: a tighter locate cap refuses a spawn site
// the emitter would have carried, which reads as a shape mismatch instead of a depth limit.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = void;
};
zfn leaf(x: u32) error{OutOfMemory}!u32 {
    @yield();
    return x * 10;
}
zfn mid(alloc: std.mem.Allocator, n: u32) error{OutOfMemory}!u32 {
    const a = try zcall leaf(1);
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
                                                    const t = try @spawn(alloc, leaf, .{7});
                                                    defer t.free(alloc);
                                                    while (t.state == .yielded) @resume(t, {});
                                                    const got: u32 = try t.state.done;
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
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, mid, .{ alloc, 12 });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    const got: u32 = try task.state.done;
    if (got != 81) {
        std.debug.print("FAIL spawn-deep-nesting-12: got {d} want 81\n", .{got});
        return error.ValueMismatch;
    }
    std.debug.print("ok spawn-deep-nesting-12: {d}\n", .{got});
}
