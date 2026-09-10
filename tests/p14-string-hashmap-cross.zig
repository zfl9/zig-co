// [V77] StringHashMap across a suspend (root-cause fix): the container lives in a frame slot and method
// calls happen after suspend/resume. The root cause is the same as container-readonly
// (register-form suspend stores) --
// the V77 z_store_index memory-form fix closes it.
const std = @import("std");
// Probe: a std.StringHashMap(u32) local container with put/get across a suspend (a real idiom).
// Expect: the normal 42.
z_fn job(alloc2: std.mem.Allocator) !u32 {
    var m: std.StringHashMap(u32) = .init(alloc2);
    defer m.deinit();
    try m.put("a", 40);
    @yield();
    try m.put("b", 2);
    return m.get("a").? + m.get("b").?;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (@resume(rt) != 1) {}
    const got: u32 = try rt.result;
    if (got != 42) {
        std.debug.print("FAIL p14-string-hashmap-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p14-string-hashmap-cross: {d}\n", .{got});
}
