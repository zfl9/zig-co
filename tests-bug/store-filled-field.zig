// Booked bug: `s.x = zcall idx(42)` on a local struct field fails the emitted-body check with
// `emit-verify-dominance`, the same ICE `store-filled-cross.zig` reports through an array element.
//
// The array version and this one cover the two spellings of "derived destination": `arr[1]` goes
// through `slice_elem_ptr`/`ptr_add`, `s.x` through `struct_field_ptr`. Both produce a real
// instruction whose definition sits before the suspension while `deliveryPtr` reads it after the
// continuation label, so the dominance check fires. Neither is special to the field or the index --
// they are the same missing precondition, which is why both are booked rather than folded into one
// exhibit.
//
// Same mechanism and expected disposition as `store-filled-local.zig`.
//
// Reproduce: ./work/run-bug.sh store-filled-field
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

const S = struct { x: u32, y: u32 };

zfn store_field() u32 {
    var s: S = .{ .x = 0, .y = 0 };
    s.x = zcall idx(42);
    return s.x;
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    const t = try @spawn(gpa.allocator(), store_field, .{});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
}
