// error: ZTaskContext.init must be a function
// `init` is the constructor hook: the spawn site calls it with `&task.ctx` as the receiver, because
// it is the only way to build a context value that points at its own address. A declaration that is
// not a function has no signature to check and no call to assemble, so the value is refused here --
// before the signature checks, and after the `z_fn` refusal (a z_fn is a function, and saying "not
// a function" about it would hide the real mistake, the keyword).
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};

    pub const init = 5;
};

z_fn leaf() u32 {
    _ = @yield();
    return 1;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const gpa = gpa_state.allocator();
    const rt = try @spawn(gpa, leaf, .{});
    while (rt.state == .yielded) @resume(rt, .{});
}
