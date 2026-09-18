// Generic z_fn @spawn instantiation -- the comptime parameter is frozen at the spawn point and
// the instance frame is synthesized synchronously during spawn (the template body is never
// analyzed). @resume re-entry
// goes through the instance func (the comptime parameter is already frozen, so it is not supplied again).
const std = @import("std");

pub const ztask_traits = struct {
    pub const ResultType = usize;
    pub const ResumeArg = struct {};
};

z_fn gen(comptime T: type, s: []const T) usize {
    _ = @yield();
    return s.len;
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const arr = [_]u8{ 1, 2, 3 };
    const rt = try @spawn(alloc, gen, .{u8, &arr});
    while (rt.state == .yielded) @resume(rt, .{});
    // Generic instance semantics: len of []const u8 = 3
    if (rt.state.done != 3) return error.GenericResultMismatch;
}
