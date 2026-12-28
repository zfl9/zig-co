// [coroutine cost: ctx growth] Head size as the inline ZContext body grows 0..32 bytes.
// The @Task() type is one per compilation, so the staircase instantiates the same
// `std.co.Task` template the compiler uses, with one context type per row and the two type
// arguments the compiler derives from it; the first row cross-checks the template against
// @Task() for the empty main-module context.
// Run: ./work/run-coroutine-cost.sh head-ctx-growth
// Reading: docs/discussions/2026-10-28-coroutine-memory-layout-and-runtime-cost.md §4.3.
const std = @import("std");

pub const ZContext = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};

const CtxEmpty = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
};
const Ctx1Byte = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
    a: u8 = 0,
};
const Ctx4Bytes = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
    a: u32 = 0,
};
const Ctx8Bytes = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
    a: u64 = 0,
};
const Ctx12Bytes = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
    a: u32 = 0,
    b: u32 = 0,
    c: u32 = 0,
};
const Ctx16Bytes = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
    a: u64 = 0,
    b: u64 = 0,
};
const Ctx24Bytes = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
    a: u64 = 0,
    b: u64 = 0,
    c: u64 = 0,
};
const Ctx32Bytes = struct {
    pub const Result = u32;
    pub const ResumeArg = void;
    a: u64 = 0,
    b: u64 = 0,
    c: u64 = 0,
    d: u64 = 0,
};

fn row(comptime ctx: type) void {
    const Head = std.co.Task(ctx, ctx.Result, ctx.ResumeArg);
    std.debug.print("ctx={d} head={d} align={d}\n", .{ @sizeOf(ctx), @sizeOf(Head), @alignOf(Head) });
}

pub fn main() void {
    std.debug.print("root @Task()={d} template={d}\n", .{
        @sizeOf(@Task()),
        @sizeOf(std.co.Task(ZContext, ZContext.Result, ZContext.ResumeArg)),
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
