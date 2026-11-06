// error: zfn return type must be able to hold a value, found 'noreturn'
// note: the head's 'state.done' payload must hold a value a caller reads back, and this type has none
// The refusal is a property of the declaration, not of a spawn: `zcall` sets no Result gate, so a
// callee that is never a spawn target would otherwise reach codegen, where the hidden-parameter
// attributes would have to state an alignment for a type that has no layout.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

zfn park() noreturn {
    while (true) {
        _ = @yield();
    }
}

zfn parent() void {
    zcall park();
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), parent, .{});
    _ = t;
}
