// [V77] StringHashMap across a suspend (root-cause fix): the container lives in a frame slot and method
// calls happen after suspend/resume. The root cause is the same as container-readonly
// (register-form suspend stores) --
// the V77 z_store_index memory-form fix closes it.
const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// Probe: a std.StringHashMap(u32) local container with put/get across a suspend (a real idiom).
// Expect: the normal 42.
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn job(alloc2: std.mem.Allocator) error{OutOfMemory}!u32 {
    var m: std.StringHashMap(u32) = .init(alloc2);
    defer m.deinit();
    try m.put("a", 40);
    _ = @yield();
    try m.put("b", 2);
    return m.get("a").? + m.get("b").?;
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{gpa.allocator()});
    while (rt.state == .yielded) @resume(rt, .{});
    const got: u32 = try rt.state.done;
    if (got != 42) {
        std.debug.print("FAIL p14-string-hashmap-cross: got {d} want 42\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p14-string-hashmap-cross: {d}\n", .{got});
}
