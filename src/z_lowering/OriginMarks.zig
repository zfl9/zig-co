//! Origin marks in the lowering pass.
//!
//! The emitter lays down more positions than the emission order has instructions: a source branch
//! becomes a `z_br`, a call site becomes its child-frame setup and status test, a spilled value
//! grows a store, and the entry dispatch belongs to the prologue. The flat body therefore cannot
//! answer "which AIR instruction is running here" from the body list alone, and the edge check that
//! compares that body with `SuspensionGraph` needs exactly that answer: the graph is derived from
//! the emission order, so the comparison has to name the instruction each branch implements.
//!
//! The walk records one mark per instruction whose lowering it begins, and everything it appends
//! until the next mark belongs to that instruction. Positions in front of the first mark -- the
//! entry dispatch, the shared exit pair, the per-site yielded edges -- belong to no instruction;
//! so do the members whose own instruction the recording replaced with a stand-in.
//!
//! A mark is a claim the emitter makes about its own output, not a second copy of the plan: the
//! checker still reads the branch targets out of the emitted instructions themselves. What the
//! marks remove is the ambiguity of "which arm wrote this `z_br`", which the flat body cannot
//! answer because the branch tags have no instruction of their own in it.

const std = @import("std");
const Air = @import("../Air.zig");
const FailureChannel = @import("./FailureChannel.zig");
const alwaysAssert = FailureChannel.alwaysAssert;

/// The mark value for a run that implements no AIR instruction.
pub const no_origin: Air.Inst.Index = @enumFromInt(std.math.maxInt(u32));

/// One run: the walk began laying `inst` down at `pos` and kept at it until the next mark.
pub const Mark = struct {
    pos: u32,
    inst: Air.Inst.Index,
};

/// The origin of every position of one flat body, resolved once. The checker asks per position, and
/// resolving after every append would make that quadratic in the body length for no reason.
pub const Table = struct {
    origins: []Air.Inst.Index = &.{},

    pub fn at(self: *const Table, pos: u32) Air.Inst.Index {
        return self.origins[pos];
    }

    pub fn deinit(self: *Table, gpa: std.mem.Allocator) void {
        gpa.free(self.origins);
        self.* = .{};
    }
};

/// Resolve the marks to one origin per position: every position takes the instruction of the last
/// mark at or before it.
///
/// Two marks may share a position. That is a member the walk recorded and then elided -- a source
/// branch, a container's own head -- so its run is empty and the later mark owns the position. A
/// mark past the end of the body, or one that does not ascend, is the walk and the body list
/// disagreeing: the walk appends both together, so neither is a program shape.
pub fn resolve(gpa: std.mem.Allocator, marks: []const Mark, body_len: usize) !Table {
    const origins = try gpa.alloc(Air.Inst.Index, body_len);
    @memset(origins, no_origin);
    var previous: u32 = 0;
    for (marks, 0..) |mark, index| {
        alwaysAssert(mark.pos < body_len, "origin mark past the end of the emitted body: mark={d} pos={d} body_len={d}", .{ index, mark.pos, body_len });
        alwaysAssert(index == 0 or mark.pos >= previous, "origin marks do not ascend: mark={d} pos={d} previous={d}", .{ index, mark.pos, previous });
        const end: usize = if (index + 1 < marks.len) marks[index + 1].pos else body_len;
        for (mark.pos..end) |pos| origins[pos] = mark.inst;
        previous = mark.pos;
    }
    return .{ .origins = origins };
}

test "origins answer the last mark at or before a position" {
    const inst_a: Air.Inst.Index = @enumFromInt(7);
    const inst_b: Air.Inst.Index = @enumFromInt(9);
    const gpa = std.testing.allocator;
    // Two positions of framing in front, a run of three, then a member the walk elided: its mark
    // and the next one share position 5, so the later instruction owns that position.
    const marks = [_]Mark{
        .{ .pos = 2, .inst = inst_a },
        .{ .pos = 5, .inst = inst_b },
        .{ .pos = 5, .inst = inst_a },
        .{ .pos = 6, .inst = inst_b },
    };
    var table = try resolve(gpa, &marks, 8);
    defer table.deinit(gpa);
    const expected = [_]Air.Inst.Index{ no_origin, no_origin, inst_a, inst_a, inst_a, inst_a, inst_b, inst_b };
    for (expected, 0..) |want, pos| try std.testing.expectEqual(want, table.at(@intCast(pos)));
}

test "a body with no marks is entirely framing" {
    const gpa = std.testing.allocator;
    var table = try resolve(gpa, &.{}, 3);
    defer table.deinit(gpa);
    for (0..3) |pos| try std.testing.expectEqual(no_origin, table.at(@intCast(pos)));
}
