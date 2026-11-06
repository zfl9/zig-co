const std = @import("std");
// [task head budget] The synthesized @Task() head is a plain Zig struct, so its field offsets are
// the compiler's business: auto layout sorts fields by alignment and moves them (measured here:
// `entry`, declared second, lands at offset 0, and the zero-sized payload shares an offset with
// `state`). Pinning offsets would therefore pin a compiler decision rather than an interface, and
// would only add churn whenever a toolchain moves one -- so this test does not.
//
// What it does pin is the head's footprint, because that is a design budget: the payload, the entry
// pointer, the u16 alignment field, the u32 size field and the state machinery fit in 16
// bytes, and the head's alignment is the pointer alignment the whole allocation is requested with. Nothing in the pass
// reads those numbers back -- spawn measures the task type, and the drive layer reads the alignment
// the spawn site stored and derives the offset -- so this is a tripwire for the budget, not for
// the ABI.
//
// This is the smallest configuration: no payload bytes and a void resume argument. A
// payload-bearing `Result` grows the head, because the state union carries it.
//
// The layout that *is* load-bearing is the declaration index of each reserved field, which the
// z-dialect constants in src/z_lowering.zig name. That half is guarded by the behavioral suite (spawn,
// drive, cancel, reclaim) and by the shape checks the pass runs on the task type, not by this file.
pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};
pub fn main() !void {
    const Task = @Task();
    std.debug.print("size={d} align={d}\n", .{ @sizeOf(Task), @alignOf(Task) });
    if (@sizeOf(Task) != 16) return error.HeadSizeDrifted;
    if (@alignOf(Task) != 8) return error.HeadAlignDrifted;
    std.debug.print("ok task-head-layout\n", .{});
}
