const std = @import("std");
// V72 graduated: pointer stability inside the frame across a suspend -- take &v before the suspend
// and store it in a const, then
// write a new value through the pointer after the suspend and read it back through the original
// variable (the same frame-slot address). Idiomatic use: an async callback context handle.
// Note: the pointer must not escape the task (after the task is done the scheduler reclaims the
// frame memory, so an external holder dangles).
z_fn job() u32 {
    var v: u32 = 5;
    const p: *u32 = &v;
    @yield();
    p.* = 9;
    return v;  // Writing through the in-frame pointer, v reads back 9
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, job, .{});
    while (@resume(rt) != 1) {}
    if (rt.result != 9) { std.debug.print("FAIL frame-ptr-stable: {d}\n", .{rt.result}); return error.SnapshotViolation; }
    std.debug.print("ok frame-ptr-stable: {d}\n", .{rt.result});
}
