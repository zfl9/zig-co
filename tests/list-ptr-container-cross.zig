const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = error{OutOfMemory}!u32;
    pub const ResumeArg = struct {};
};
// Container pointer parameter (main's ArrayList; the z_fn appends and reads across
// a suspend). Sibling of ptr-param-family-cross (u32 half); this half carries its own
// error-union ResultType.
// NOTE: inferred error set explicitized (z_fn with inferred error set is rejected).
z_fn list_ptr(gpa: std.mem.Allocator, list: *std.ArrayList(u32)) error{OutOfMemory}!u32 {
    _ = @yield();
    try list.append(gpa, 42);
    var total: u32 = 0;
    for (list.items) |v| total += v;
    return total;
}
pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(gpa);
    try list.append(gpa, 10);
    try list.append(gpa, 20);
    const r = try @spawn(gpa, list_ptr, .{ gpa, &list });
    while (r.state == .yielded) @resume(r, .{});
    const v: u32 = try r.state.done;
    // 10+20+42 = 72
    if (v != 72) return error.ListPtrWant72;
    if (list.items.len != 3) return error.ListLenWant3;
}
