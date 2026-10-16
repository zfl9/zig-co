// error: enum 'builtin.CallModifier' has no member named 'z_call'
// Companion to rej-call-zmodifier.zig: the unquoted spelling `.z_call` never reaches Sema,
// because `z_call` is a keyword and the parser rejects it first, leaving the Sema modifier
// path untested. The quoted spelling `.@"z_call"` parses as an enum literal and reaches
// @call's modifier interpretation, where the operand type is std.builtin.CallModifier --
// z_call is not a member there (the z syntax is a keyword, not a modifier), so this case
// pins the rejection at the Sema level. The body leads with the sanctioned spelling
// (`z_call leaf(3)`, which also satisfies the spec 1.1 must-contain rule), so the contrast is
// explicit and the modifier diagnostic is the single cause; error recovery afterwards
// additionally trips the z_lower pseudo-instruction backstop, which is noise, not the verdict.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

z_fn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}

z_fn mid() u32 {
    _ = z_call leaf(3);
    return @call(.@"z_call", leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
