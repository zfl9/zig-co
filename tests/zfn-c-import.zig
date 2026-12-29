// @cImport C interop across a suspend (a real network program wrapping a C library) --
// using abs() from the system libc header (stdio.h): calling a C function across a suspend.
// Note: a relative @cInclude path reports "libc headers not available" by mistake in the z fork
// (the path-resolution failure path); absolute paths and system headers work.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
const c = @cImport({
    @cInclude("stdlib.h");
});

pub const ZContext = struct {
    pub const Result = i32;
    pub const ResumeArg = void;
};
zfn cabs(v: i32) i32 {
    @yield();
    return c.abs(v);
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, cabs, .{-42});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state.done != 42) return error.Want42;
    std.debug.print("ok: c-import abs\n", .{});
}
