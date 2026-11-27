// packed struct bitfield snapshot read across a suspend plus a write after the read:
// Fix chain: (1) the field-name table is lazy during scanning (nameIndex null), so it is re-read after
// resolveFields and the u5 snapshot type can be inferred -> the value enters its spill slot
// (evaluated at the read point 7, not replayed);
// (2) zAirMemReadDirty gained value-transform unary descent (bitcast/trunc and friends) --
// the packed read chain load -> bitcast -> shr -> trunc no longer breaks (it once admitted replay -> a silent
// wrong value 409, violating the snapshot red line). The plain struct control (snapshot-field-
// mid-mutation) is unaffected.
const std = @import("std");
const Heap = @import("lib/Heap.zig");
// packed bitfield snapshot read across a suspend plus a user write before the suspend.
// Expect: 709 (7*100 + 9; v keeps the snapshot value 7 from read time and is not crossed by p.b=4).
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
const P = packed struct { a: u3, b: u5, c: u8 };
zfn job() u32 {
    var p: P = .{ .a = 3, .b = 7, .c = 9 };
    const v = p.b;
    p.b = 4;
    _ = @yield();
    return @as(u32, v) * 100 + p.c;
}
pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 709) {
        std.debug.print("FAIL p01-packed-field-cross: got {d} want 709\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok p01-packed-field-cross: {d}\n", .{got});
}
