// error: expected type 'u32', found 'void'
// A station argument whose type does not match the child parameter. The second line the compiler
// prints for this case (`TODO (LLVM): z_call marker reached codegen: the z pass left it behind`) is a
// downstream symptom, not a second defect: the failing z_fn never reaches the lowering hook, and the
// spawn that references it then declines at `ensureFuncBodyUpToDate` because the child's body analysis
// failed, so the caller -- whose own body analysis did finish -- hands the leftover marker to the
// backend. See docs/sessions/2026-09-18-sema-error-double-report.md.
const std = @import("std");
z_fn leaf(a: u32) void {
    _ = a;
    @yield();
}
z_fn comp() void {
    z_call leaf({});
}
pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa.allocator(), comp, .{});
    _ = t;
}
