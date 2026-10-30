// [coroutine cost: ctx growth] Head size as the inline ZTaskContext body grows 0..32 bytes.
// The root @Task() type is one per compilation, so the staircase instantiates the same
// `std.ztask.Task` template the compiler uses, with one context type per row; the first row
// cross-checks the template against @Task() for the empty root context.
// Run: ./work/tools/suites/run-coroutine-cost-probes.sh head-ctx-growth
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §4.3.
const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = u32;
    pub const ResumeArg = struct {};
};

const CtxEmpty = struct {};
const Ctx1Byte = struct { a: u8 = 0 };
const Ctx4Bytes = struct { a: u32 = 0 };
const Ctx8Bytes = struct { a: u64 = 0 };
const Ctx12Bytes = struct { a: u32 = 0, b: u32 = 0, c: u32 = 0 };
const Ctx16Bytes = struct { a: u64 = 0, b: u64 = 0 };
const Ctx24Bytes = struct { a: u64 = 0, b: u64 = 0, c: u64 = 0 };
const Ctx32Bytes = struct { a: u64 = 0, b: u64 = 0, c: u64 = 0, d: u64 = 0 };

fn row(comptime ctx: type) void {
    const Head = std.ztask.Task(ctx, u32, struct {});
    std.debug.print("ctx={d} head={d} align={d}\n", .{ @sizeOf(ctx), @sizeOf(Head), @alignOf(Head) });
}

pub fn main() void {
    std.debug.print("root @Task()={d} template={d}\n", .{
        @sizeOf(@Task()),
        @sizeOf(std.ztask.Task(ZTaskContext, u32, struct {})),
    });
    row(CtxEmpty);
    row(Ctx1Byte);
    row(Ctx4Bytes);
    row(Ctx8Bytes);
    row(Ctx12Bytes);
    row(Ctx16Bytes);
    row(Ctx24Bytes);
    row(Ctx32Bytes);
}
