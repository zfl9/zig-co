// Two zfns with inferred error sets (`!u32`) and one with a declared set (`anyerror!u32`), all
// three on the same machine signature `fn(u32) DriveStatus`. The declared-set body interns that
// machine type first, so each inferred declaration registers against a function type that already
// exists; the assertions below keep the machine type shared while requiring each declaration's own
// inferred set (`error.A` for one, `error.B` for the other).
//
// One compilation unit, one file: the order is what makes the shared type pre-exist, so this case
// must not be split into separate modules.

const std = @import("std");

pub const ZTaskContext = struct {
    pub const Result = anyerror!u32;
    pub const ResumeArg = struct {};
};

zfn declared(id: u32) anyerror!u32 {
    _ = @yield();
    return id;
}

zfn inferred_a(id: u32) !u32 {
    _ = @yield();
    if (id == 1) return error.A;
    return id;
}

zfn inferred_b(id: u32) !u32 {
    _ = @yield();
    if (id == 2) return error.B;
    return id;
}

pub fn main() !void {
    const gpa = std.heap.page_allocator;

    const ok = try @spawn(gpa, declared, .{7});
    defer ok.free(gpa);
    while (ok.state == .yielded) @resume(ok, .{});
    if (ok.state.done) |value| {
        if (value != 7) return error.DeclaredWrongValue;
    } else |_| return error.DeclaredFailed;

    const a_err = try @spawn(gpa, inferred_a, .{1});
    defer a_err.free(gpa);
    while (a_err.state == .yielded) @resume(a_err, .{});
    if (a_err.state.done) |_| {
        return error.AMissingError;
    } else |err| {
        if (err != error.A) return error.AWrongError;
    }

    const b_err = try @spawn(gpa, inferred_b, .{2});
    defer b_err.free(gpa);
    while (b_err.state == .yielded) @resume(b_err, .{});
    if (b_err.state.done) |_| {
        return error.BMissingError;
    } else |err| {
        if (err != error.B) return error.BWrongError;
    }

    const a_ok = try @spawn(gpa, inferred_a, .{3});
    defer a_ok.free(gpa);
    while (a_ok.state == .yielded) @resume(a_ok, .{});
    if (a_ok.state.done) |value| {
        if (value != 3) return error.AWrongValue;
    } else |_| return error.AUnexpectedError;

    const b_ok = try @spawn(gpa, inferred_b, .{4});
    defer b_ok.free(gpa);
    while (b_ok.state == .yielded) @resume(b_ok, .{});
    if (b_ok.state.done) |value| {
        if (value != 4) return error.BWrongValue;
    } else |_| return error.BUnexpectedError;
}
