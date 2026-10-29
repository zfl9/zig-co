// error: expected type 'u32', found 'void'
// A call argument whose type does not match the child parameter. The second line the compiler
// prints for this case (`zcall was not lowered by the z lowering pass`) is a
// downstream symptom, not a second defect: the failing zfn never reaches the lowering hook, and the
// spawn that references it then declines at `ensureFuncBodyUpToDate` because the child's body analysis
// failed, so the caller -- whose own body analysis did finish -- hands the leftover pseudo-instruction to the
// backend. See docs/sessions/2026-09-18-sema-error-double-report.md.
const std = @import("std");
zfn leaf(a: u32) void {
    _ = a;
    @yield();
}
zfn comp() void {
    zcall leaf({});
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
