// Booked bug: `@bitCast` accepts an array whose element has no guaranteed in-memory layout.
// With a comptime-known `[1]Auto` source (an auto-layout struct), Sema's `bitCastVal` hits
// `assert(val_ty.hasWellDefinedLayout(zcu))` at `src/Sema/bitcast.zig:85` and aborts instead of
// rejecting the cast gracefully. A runtime-unknown value of the same types compiles, so the two
// paths disagree.
//
// Reproduce with the stage3 binary built at source stamp 4cabff5ea9a99ba2c8b3923efec6380efae6423f1b479527f4cf132973e162ab:
//   ZIG_LOCAL_CACHE_DIR=work/cache/local ZIG_GLOBAL_CACHE_DIR=work/cache/global \
//     ./zig build-exe -fno-emit-bin -O Debug \
//       tests-bug/bug-bitcast-array-auto-struct-layout-crash.zig
// rc=134 (SIGABRT). `./zig ast-check` returns 0; the crash needs Sema, not just parsing.
// `-O ReleaseFast` aborts the same way. Control: casting `Auto` directly to `u16` is refused
// gracefully by the `.struct` branch of `zirBitcast`.
//
// Repair route: make `zirBitcast` reject arrays (and vectors) whose element type fails
// `Type.hasWellDefinedLayout`, mirroring its `.struct`/`.union` guard, then promote this exhibit
// to `tests-reject/` and remove it from `tests-bug/`.
const Auto = struct { a: u8, b: u8 };

pub fn main() void {
    const source: [1]Auto = .{.{ .a = 1, .b = 2 }};
    const bits: [1]u16 = @bitCast(source);
    _ = bits;
}
