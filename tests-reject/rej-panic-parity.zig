// error: TODO (LLVM): z_yield marker reached codegen (z_lower NYI)
// Boundary survey bnd-panic-parity: behavior parity between @panic in a z_fn and @panic in a plain fn.
// Expect (flatten status quo): REJECT (panic/unreach shapes land in the deny-list, whole-function TODO) --
// only "rejects loudly" is pinned down; anything but CRASH/RUNFAIL is acceptable, and RUNFAIL
// (compiles then dies at run time) is equally valid map data.
// Target (keep-body): fatal noreturn just like plain-fn-panic (process termination); this probe
// will then move to
// a child-process exit-code comparison harness (panic cannot be RUN=PASS); for now it only accepts REJECT.
const std = @import("std");
pub const ztask_meta = struct { pub const ResultType = u32; pub const ResumeArg = struct {}; };

z_fn comp() u32 {
    _ = @yield();
    @panic("boom");
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const alloc = gpa.allocator();
    const t = try @spawn(alloc, comp, .{});
    switch (t.state) {
        .yielded => {},
        else => return error.NotYielded,
    }
    @resume(t, .{});
    return error.ShouldHavePanicked;
}
