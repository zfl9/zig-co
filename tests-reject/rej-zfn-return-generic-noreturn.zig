// error: zfn return type must be able to hold a value, found 'noreturn'
// note: the head's 'state.done' payload must hold a value a caller reads back, and this type has none
// The generic instantiation path into the same gate. A template's declared return type can be a
// comptime parameter, so the type only becomes concrete at the call; the instance's result is
// checked where the instantiation registers it, not only at the declaration.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = void;
    pub const ResumeArg = struct {};
};

zfn gen(comptime T: type) T {
    _ = @yield();
    unreachable;
}

zfn comp() void {
    _ = zcall gen(noreturn);
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), comp, .{});
    _ = t;
}
