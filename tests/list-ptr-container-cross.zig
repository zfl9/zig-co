const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// Container pointer parameter (main's ArrayList; the zfn appends and reads across
// a suspend). Sibling of ptr-param-family-cross (u32 half); this half carries its own
// error-union Result.
// NOTE: the error set is spelled out so the spawn signatures name one root result type; an
// inferred set works in a zfn too (tests/zfn-inferred-errset-fs-write.zig).
zfn list_ptr(gpa: std.mem.Allocator, list: *std.ArrayList(u32)) error{OutOfMemory}!u32 {
    _ = @yield();
    try list.append(gpa, 42);
    var total: u32 = 0;
    for (list.items) |v| total += v;
    return total;
}
pub fn main() !void {
    var gpa_state: Heap = .{};
    defer gpa_state.deinit();
    const gpa = gpa_state.allocator();
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 10);
    try list.append(gpa, 20);
    const t = try @spawn(gpa, list_ptr, .{ gpa, &list });
    defer t.free(gpa);
    while (t.state == .yielded) @resume(t, .{});
    const v: u32 = try t.state.done;
    // 10+20+42 = 72
    if (v != 72) return error.ListPtrWant72;
    if (list.items.len != 3) return error.ListLenWant3;
}
