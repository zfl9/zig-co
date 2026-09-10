// [R2 graduated] @cImport C interop across a suspend (a real network program wrapping a C library) --
// using abs() from the system libc header (stdio.h): calling a C function across a suspend.
// Note: a relative @cInclude path reports "libc headers not available" by mistake in the z fork
// (the path-resolution failure path); absolute paths and system headers work -- proven in R2.
const std = @import("std");
const c = @cImport({
    @cInclude("stdlib.h");
});

z_fn cabs(v: i32) i32 {
    @yield();
    return c.abs(v);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, cabs, .{-42});
    while (@resume(rt) != 1) {}
    if (rt.result != 42) std.debug.panic("want 42, got {d}", .{rt.result});
    std.debug.print("ok: cimport abs\n", .{});
}
