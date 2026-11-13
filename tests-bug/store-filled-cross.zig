// Booked bug: `arr[1] = zcall idx(42)` fails the emitted-body check with `emit-verify-dominance`.
//
// Same mechanism as `store-filled-local.zig`, but here the destination is a *derived* pointer whose
// definition is a real instruction (a `ptr_add`/`slice_elem_ptr`, or the field pointer of
// `store-filled-field.zig`), not a parameter's invisible `.arg`. The delivery reads that pointer
// after the continuation label, while its definition was laid down before the suspension, so the
// emitter's dominance check sees a use at `use_pos` that precedes the definition at `def_pos` and
// reports the ICE:
//
//   verify-operand: candidate_inst=... candidate_tag=load use_tag=bitcast use_pos=...
//   verify-dominance: def_pos=... use_pos=... def_block=... use_block=...
//   failure: emit-verify-dominance use_tag=bitcast
//
// The compile-time crash is the visible half of the same defect the parameter exhibit shows
// silently: the destination pointer is not usable on the resumed side and nothing checks that.
//
// Expected disposition: same fix as `store-filled-local.zig`. The dominance ICE should disappear
// as a consequence, not by widening the check.
//
// Reproduce: ./work/run-bug.sh store-filled-cross
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn idx(v: u32) u32 {
    _ = @yield();
    return v;
}

zfn store_through(arr: []u32) u32 {
    arr[1] = zcall idx(42);
    return arr[1];
}

pub fn main() !void {
    var gpa: std.heap.GeneralPurposeAllocator(.{}) = .{};
    var storage = [_]u32{ 0, 0, 0 };
    const t = try @spawn(gpa.allocator(), store_through, .{storage[0..]});
    while (t.state == .yielded) @resume(t, .{});
    if (t.state != .done) return error.NotDone;
    if (t.state.done != 42) return error.BadResult;
    if (storage[1] != 42) return error.BadStore;
}
