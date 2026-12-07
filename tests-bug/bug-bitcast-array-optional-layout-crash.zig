// Booked bug: `@bitCast` accepts an array of non-pointer-like optionals, whose element has no
// guaranteed in-memory layout. A comptime-known `[1]?u8` source makes Sema's `bitCastVal` hit
// `assert(val_ty.hasWellDefinedLayout(zcu))` at `src/Sema/bitcast.zig:85` and abort.
//
// Reproduce with the stage3 binary built at source stamp abd65470c59ccbda5eb85a3d0ee025c22620eeb2a500128e5383efc27f8bffdf:
//   ZIG_LOCAL_CACHE_DIR=work/cache/local ZIG_GLOBAL_CACHE_DIR=work/cache/global \
//     ./zig build-exe -fno-emit-bin -O Debug \
//       tests-bug/bug-bitcast-array-optional-layout-crash.zig
// rc=134 (SIGABRT). Control: a direct `@bitCast` from `?u8` is rejected gracefully by the
// `.optional` branch of `zirBitcast`; wrapping the same element in an array bypasses that guard.
//
// Repair route: check the element type's `Type.hasWellDefinedLayout` for array operands and
// destinations in `zirBitcast`, then promote this exhibit to `tests-reject/` and remove it here.
pub fn main() void {
    const source: [1]?u8 = .{null};
    const bits: [1]u16 = @bitCast(source);
    _ = bits;
}
