const std = @import("std");
const Heap = @import("lib/Heap.zig");
pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};
// Graduated from tests-bug/struct-method-call-link-crash.zig: a struct method
// call snapshot read across a suspend.
//
// Evidence chain: the method call c.get() has the AstGen tag field_call
// (not .call) -- the call-result scan, ordinary `.call` result-type inference and replay short-circuiting were all
// written for .call -> method calls never entered the scan -> the slot was absent -> the guard
// rejected -> zfn body analysis failed -> a half-built NAV entered linking -> an empty-name symbol
// symtab assert crash. The fix is the three-part set:
//   - the call-result scan collects .field_call (auto/never_tail/always_inline)
//   - fieldCallRetTy: obj value instruction -> struct -> field func / decl reverse lookup of the ret ty
//   - zirStructMethodRetTy: the method nav does not exist during scanning, so look up declaration
//   -> func ret_ty from the struct
//     declaration-time ZIR (the decls body of the struct_decl extra)
//
// Semantics: v = c.get() snapshots 5 (a spill slot, kept fresh by boundary reloads); after c.inc() c.n=6;
// after the suspend return v*1000 + c.n -> 5006.
const Counter = struct {
    n: u32,
    fn inc(self: *Counter) void {
        self.n += 1;
    }
    fn get(self: Counter) u32 {
        return self.n;
    }
};

zfn job() u32 {
    var c = Counter{ .n = 5 };
    const v = c.get();
    c.inc();
    _ = @yield();
    return v * 1000 + c.n;
}

pub fn main() !void {
    var gpa: Heap = .{};
    defer gpa.deinit();
    const task = try @spawn(gpa.allocator(), job, .{});
    defer task.free(gpa.allocator());
    while (task.state == .yielded) @resume(task, .{});
    const got: u32 = task.state.done;
    if (got != 5006) {
        std.debug.print("FAIL method-call-snapshot: got {d} want 5006\n", .{got});
        return error.SnapshotViolation;
    }
    std.debug.print("ok method-call-snapshot: {d}\n", .{got});
}
