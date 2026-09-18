const std = @import("std");
pub const ztask_traits = struct {
    pub const ResultType = u32;
    pub const ResumeArg = struct {};
};
// V71 graduated: enum value copy const binding across a suspend (const v: Color = c), with c rewritten
// to .blue before the suspend -- snapshot semantics: v = green(1) from definition time (1002). This
// shape has no
// validate_const in AstGen (an explicit-type const local = alloc+make_ptr_const) --
// the V71 zUserStoreBetween write-target root filter (writing c no longer kills the read of v) plus
// the alloc_tys
// interned registration fix let frame-slot promotion carry it directly.

// V69 probe graduated: enum value copy const binding across a suspend (var c's value copied into const v)
// -- expects a compile-time reject (when the enum is not spilled into an explicit-type frame slot
// the chain root is a generic stack local,
// so it takes the generic "local used across a suspend point" reject, not snapshot wording).
const Color = enum { red, green, blue };

z_fn job() u32 {
    var c = Color.green;
    const v: Color = c;
    c = .blue;
    _ = @yield();
    return @as(u32, @intFromEnum(v)) * 1000 + @as(u32, @intFromEnum(c));
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const rt = try @spawn(gpa.allocator(), job, .{});
    while (rt.state == .yielded) @resume(rt, .{});
    const expected: u32 = 1002;
    if (rt.state.done != expected) {
        std.debug.print("FAIL enum-var-copy-snapshot: got {d} want 1002\n", .{rt.state.done});
        return error.SnapshotViolation;
    }
    std.debug.print("ok enum-var-copy-snapshot: {d}\n", .{rt.state.done});
}
