const std = @import("std");
const Heap = @import("lib/Heap.zig");

// mode-scope: safety-only
//
// The drive guard (`TaskDrive.emitDriveGuard`) decides panic versus bare `unreach` from the
// function-level optimize mode alone; it cannot see the `@setRuntimeSafety` scope, because the pass
// runs after Sema and neither the AIR nor the z instructions carry the resolved safety bit. This
// case pins that limitation where it is observable: a terminal re-drive inside
// `@setRuntimeSafety(false)` still panics in Debug/ReleaseSafe.
//
// tests/resume-after-done-panics.zig pins the mode-level half (the same re-drive panics with safety
// on and does not with safety off). If the guard ever learns the scope, that case keeps passing and
// this one turns red: update this pin and the drive-guard rule in `docs/z-spec.md` together
// rather than loosening the case.
//
// Why the scope: in ReleaseFast/ReleaseSmall the guard is a bare `unreach`, which LLVM may use to
// fold the `state != .done` check into `error.NotDone`, so the case only holds with safety checks.
//
// Why a custom handler: the engine judges a case by exit status, and an aborting process is
// indistinguishable from any other run failure. The handler translates "the guard's panic arrived
// at the intended spot" into exit status 0 and every other shape into a nonzero status.
pub const panic = std.debug.FullPanic(guardHandler);

var armed = false;

fn guardHandler(msg: []const u8, ret_addr: ?usize) noreturn {
    _ = ret_addr;
    if (!armed) std.process.exit(1); // panicked before the re-drive: wrong entry point
    if (!std.mem.eql(u8, msg, "reached unreachable code")) std.process.exit(2);
    std.process.exit(0);
}

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

zfn worker() u32 {
    @yield();
    return 7;
}

pub fn main() !void {
    var heap: Heap = .{};
    defer heap.deinit();
    const alloc = heap.allocator();
    const task = try @spawn(alloc, worker, .{});
    defer task.free(alloc);
    while (task.state == .yielded) @resume(task, {});
    if (task.state != .done) return error.NotDone;
    armed = true;
    // The scope asks for no checks; the pass answers from the mode and still panics here in
    // Debug/ReleaseSafe. This pins the limitation, not a supported re-drive.
    @setRuntimeSafety(false);
    @resume(task, {});
    // The guard never returns; reaching this line means it did not fire.
    std.process.exit(3);
}
