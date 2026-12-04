// A type query builtin (`@typeInfo`, `@sizeOf`, `@bitSizeOf`, `@alignOf`, `@typeName`,
// `@FieldType`, `@hasField`, `@hasDecl`, `@offsetOf`, `@bitOffsetOf`) accepts a value as well as a
// type. The value form is the `@TypeOf(value)` reading: the operand's static type is queried, with
// no dereference, coercion, or unwrapping. The operand is analyzed for its type only, so it may be
// runtime and is not evaluated at runtime; a call is not emitted, though its callee body is
// analyzed exactly as in the `@TypeOf(value)` form, so compile errors inside it are reported.
const std = @import("std");

const S = struct {
    a: u8,
    b: u32,

    pub fn decl() void {}
};

const Packed = packed struct {
    x: u1,
    y: u7,
};

const E = enum { a, b };

var evaluations: u32 = 0;

fn touch() u32 {
    evaluations += 1;
    return 0;
}

fn wrap(value: u32) u32 {
    return value;
}

// A type-valued expression is evaluated to the type it denotes; it is not a value of type `type`.
fn computedType() type {
    return u32;
}

fn undefinedSize() usize {
    const value: u32 = undefined;
    return @sizeOf(value);
}

// The query must work in a comptime context even though `value` is runtime.
fn array_len(value: anytype) usize {
    const bytes: [@sizeOf(value)]u8 = undefined;
    return bytes.len;
}

fn field_size(value: anytype) usize {
    const bytes: [@sizeOf(@FieldType(value, "v"))]u8 = undefined;
    return bytes.len;
}

fn field_param(value: anytype, comptime v: @FieldType(value, "v")) u32 {
    return v;
}

fn field_ret(value: anytype) @FieldType(value, "v") {
    return value.v;
}

fn check(ok: bool, name: []const u8) void {
    if (!ok) {
        std.debug.print("FAIL type-query-value-operand: {s}\n", .{name});
        @panic("type query value operand");
    }
}

fn typeQueryChecks() void {
    var x: u32 = 7;
    x += 1;
    var byte: u8 = 3;
    byte += 1;
    const ptr: *u8 = &byte;
    const s: S = .{ .a = 1, .b = 2 };
    const p: Packed = .{ .x = 1, .y = 0 };
    const e: E = .a;
    const tuple = .{ @as(u32, 1), @as(u16, 2) };

    // Every value form agrees with the `@TypeOf`-wrapped form.
    check(@sizeOf(x) == @sizeOf(@TypeOf(x)), "@sizeOf");
    check(@bitSizeOf(x) == @bitSizeOf(@TypeOf(x)), "@bitSizeOf");
    check(@alignOf(x) == @alignOf(@TypeOf(x)), "@alignOf");
    check(std.mem.eql(u8, @typeName(x), @typeName(@TypeOf(x))), "@typeName");
    check(@typeInfo(x) == .int, "@typeInfo");
    check(@FieldType(s, "b") == @FieldType(@TypeOf(s), "b"), "@FieldType");
    check(@hasField(s, "b") == @hasField(@TypeOf(s), "b"), "@hasField");
    check(@hasDecl(s, "decl") == @hasDecl(@TypeOf(s), "decl"), "@hasDecl");
    check(@offsetOf(s, "b") == @offsetOf(@TypeOf(s), "b"), "@offsetOf");
    check(@bitOffsetOf(p, "y") == @bitOffsetOf(@TypeOf(p), "y"), "@bitOffsetOf");

    // A value operand queries its own type, never what it points at or coerces to.
    check(@sizeOf(ptr) == @sizeOf(*u8), "pointer value");
    check(@typeInfo(ptr) == .pointer, "pointer @typeInfo");
    check(@typeInfo(e) == .@"enum", "enum value");
    check(@typeInfo(.a) == .enum_literal, "enum literal");
    check(@hasField(s, "decl") == false, "@hasField is not @hasDecl");

    // A comptime container's type is the container type, not the type of one element.
    check(@sizeOf(tuple) == @sizeOf(@TypeOf(tuple)), "comptime container");

    // A type operand keeps the old semantics: `T` is the queried type, not `type`.
    const T: type = u32;
    check(@sizeOf(T) == 4, "type operand @sizeOf");
    check(@typeInfo(T) == .int, "type operand @typeInfo");
    check(std.mem.eql(u8, @typeName(T), "u32"), "type operand @typeName");

    // A computed type operand is evaluated to the type it denotes; the `@TypeOf` reading would
    // query the type of the value, which is `type` itself.
    check(@sizeOf(computedType()) == 4, "computed type operand @sizeOf");
    check(@typeInfo(computedType()) == .int, "computed type operand @typeInfo");
    check(std.mem.eql(u8, @typeName(computedType()), "u32"), "computed type operand @typeName");
    check(@sizeOf(@TypeOf(computedType())) == @sizeOf(type), "computed type value has type `type`");

    // Layout answers on a value match the declared layout.
    check(@bitOffsetOf(p, "y") == 1, "packed layout");
    check(@alignOf(s) == 4, "struct align");
    check(@bitSizeOf(p) == 8, "packed bit size");
}

fn signatureChecks() void {
    var x: u32 = 7;
    x += 1;
    const s: S = .{ .a = 1, .b = 2 };
    const with_v = struct { v: u16 };

    check(array_len(x) == 4, "array length from runtime value");
    check(array_len(u32) == 4, "array length from a type-valued argument");
    check(field_size(with_v{ .v = 1 }) == 2, "array length from field type");
    check(field_param(with_v{ .v = 3 }, 3) == 3, "parameter type from anytype value");
    check(field_ret(with_v{ .v = 4 }) == 4, "return type from anytype value");
    _ = s;
}

fn evaluationChecks() void {
    check(evaluations == 0, "operand not evaluated yet");
    const n = @sizeOf(touch());
    check(n == 4, "@sizeOf of a call result");
    check(evaluations == 0, "@sizeOf did not evaluate the operand");
    const wrapped = @sizeOf(wrap(touch()));
    check(wrapped == 4, "@sizeOf of a nested call result");
    check(evaluations == 0, "@sizeOf did not evaluate a call argument");
    check(undefinedSize() == 4, "undefined operand is never read");
}

pub fn main() void {
    typeQueryChecks();
    signatureChecks();
    evaluationChecks();
    std.debug.print("ok type-query-value-operand\n", .{});
}
