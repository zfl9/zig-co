const std = @import("std");
const Zir = std.zig.Zir;

pub fn main() !void {
    const Data = Zir.Inst.Data;
    const FieldEnum = Data.FieldEnum;
    const enum_info = @typeInfo(FieldEnum).@"enum";

    std.debug.print(
        "sizeof(Data)={d} union_fields={d} field_enum_len={d} field_enum_tag_type={s} sizeof(FieldEnum)={d}\n",
        .{
            @sizeOf(Data),
            @typeInfo(Data).@"union".fields.len,
            enum_info.fields.len,
            @typeName(enum_info.tag_type),
            @sizeOf(FieldEnum),
        },
    );

    // Write one known field and dump every byte of the union, so the hidden safety tag's offset and
    // width are visible rather than inferred.
    // Initialise through the union itself (never by poking bytes: that is what trips the very
    // check under study, since the hidden tag byte would then hold an arbitrary pattern).
    var value: Data = .{ .pl_node = .{ .src_node = @enumFromInt(7), .payload_index = 9 } };

    const bytes: *const [@sizeOf(Data)]u8 = @ptrCast(&value);
    std.debug.print("pl_node enum value={d} bytes:", .{@intFromEnum(FieldEnum.pl_node)});
    for (bytes, 0..) |byte, index| {
        std.debug.print(" {d}={x:0>2}", .{ index, byte });
    }
    std.debug.print("\n", .{});
}
