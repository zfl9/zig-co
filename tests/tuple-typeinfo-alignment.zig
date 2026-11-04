const std = @import("std");

// An ordinary tuple declares no field alignments, so `@typeInfo` must report each field type's
// natural alignment and the ABI layout must keep the size, alignment and offsets it had before
// tuple field alignments existed. Declared tuple alignments are internal to the z lowering pass
// and must not leak into these numbers. The tuple type is built from runtime parameters because
// a fully comptime literal records its elements as comptime fields, which take no storage.
fn make(a: u8, b: u64) @TypeOf(.{ a, b }) {
    return .{ a, b };
}

pub fn main() void {
    const value = make(1, 2);
    const tuple_ty = @TypeOf(value);

    const fields = @typeInfo(tuple_ty).@"struct".fields;
    if (fields.len != 2) @panic("tuple field count");
    if (fields[0].alignment != 1) @panic("u8 field alignment");
    if (fields[1].alignment != @alignOf(u64)) @panic("u64 field alignment");

    if (@alignOf(tuple_ty) != @alignOf(u64)) @panic("tuple alignment");
    if (@sizeOf(tuple_ty) != 16) @panic("tuple size");
    if (@offsetOf(tuple_ty, "1") != 8) @panic("second field offset");
}
