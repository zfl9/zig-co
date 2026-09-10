const std = @import("std");
// Anonymous struct across a suspend (graduated after the Air-concrete collection pass):
// var s = struct{...}{...}; the alloc type inferred at the resolve point is already known (a complete
// anonymous struct type) -> it enters the frame -> cross-segment field snapshot reads/writes work.
// Expect 5009 (v=5 snapshot + s.x=9).
// The old design (guessing the type from ZIR at declaration time) could not solve anonymous structs
// (zirTypeInstLazy returns null for an extended struct_decl) -> graceful reject; the two-pass
// architecture removed that limit.
z_fn job() u32 {
    var s = struct { x: u32, y: u32 }{ .x = 5, .y = 3 };
    const v = s.x;
    s.x = 9;
    @yield();
    return v * 1000 + s.x;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (@resume(rt) != 1) {}
    std.debug.print("ok: {d}\n", .{rt.result});
    if (rt.result != 5009) {
        std.debug.print("FAIL anon-struct-field-read-cross: got {d} want 5009\n", .{rt.result});
        return error.SnapshotViolation;
    }
}
