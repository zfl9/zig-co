// Booked bug: `Result = noreturn` crashes the compiler before codegen finishes.
//
// `noreturn` has no runtime value, but `Sema.typeHasOnePossibleValue` answers it with
// `Value.unreachable`, so the zero-bit result path treats it like any other single-valued result:
// the caller hands the child a typed null and no result store is emitted. The hidden-parameter
// attribute pass then asks the result type for its ABI alignment; `Type.abiAlignmentInner` has
// `unreachable` for `.noreturn` because a type with no value has no layout, and the compiler
// panics in `addZfnHiddenParamAttrs` (`src/codegen/llvm.zig`).
//
// The same no-value question exists for `ResumeArg = noreturn`: it is accepted, and the first drive
// yields, but neither `@resume` nor `@cancel` can form its argument (`undefined` is rejected with
// "cannot cast to noreturn"), so the task can never leave `.yielded`. That shape needs the same
// decision even though it does not reach this crash.
//
// Expected disposition: either a clean rejection ("Result must have a runtime representation",
// alongside the comptime-only family) or a defined accepted layout with no panic. If rejected,
// move this exhibit to `tests-reject/` with the exact `// error:` annotation; if accepted, move it
// to `tests/` and assert the first drive.
//
// Reproduce: ./work/run-bug.sh zst-noreturn-result
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = noreturn;
    pub const ResumeArg = struct {};
};

zfn worker() noreturn {
    _ = @yield();
    unreachable;
}

pub fn main() !void {
    var gpa_state = std.heap.GeneralPurposeAllocator(.{}){};
    const t = try @spawn(gpa_state.allocator(), worker, .{});
    if (t.state != .yielded) return error.BadState;
}
