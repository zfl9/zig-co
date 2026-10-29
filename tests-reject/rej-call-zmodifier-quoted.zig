// error: enum 'builtin.CallModifier' has no member named 'zcall'
// Companion to rej-call-zmodifier.zig: the unquoted spelling `.zcall` never reaches Sema,
// because `zcall` is a keyword and the parser rejects it first, leaving the Sema modifier
// path untested. The quoted spelling `.@"zcall"` parses as an enum literal and reaches
// @call's modifier interpretation, where the operand type is std.builtin.CallModifier --
// zcall is not a member there (the z syntax is a keyword, not a modifier), so this case
// pins the rejection at the Sema level. The body leads with the sanctioned spelling
// (`zcall leaf(3)`, which also satisfies the must-contain rule), so the contrast is
// explicit and the modifier diagnostic is the single cause; error recovery afterwards
// additionally trips the z lowering pseudo-instruction backstop, which is noise, not the verdict.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

zfn leaf(v: u32) u32 {
    _ = @yield();
    return v * 10;
}

zfn mid() u32 {
    _ = zcall leaf(3);
    return @call(.@"zcall", leaf, .{3});
}

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const rt = try @spawn(alloc, mid, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
