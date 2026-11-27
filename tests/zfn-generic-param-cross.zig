// Generic zfn @spawn instantiation -- the comptime parameter is frozen at the spawn point and
// the instance frame is synthesized synchronously during spawn (the template body is never
// analyzed). @resume re-entry
// goes through the instance func (the comptime parameter is already frozen, so it is not supplied again).
const std = @import("std");
const Heap = @import("lib/Heap.zig");

pub const ZTaskContext = struct {
    pub const Result = usize;
    pub const ResumeArg = struct {};
};

zfn gen(comptime T: type, s: []const T) usize {
    _ = @yield();
    return s.len;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const alloc = gpa.allocator();
    const arr = [_]u8{ 1, 2, 3 };
    const task = try @spawn(alloc, gen, .{ u8, &arr });
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, .{});
    // Generic instance semantics: len of []const u8 = 3
    if (task.state.done != 3) return error.GenericResultMismatch;
}
