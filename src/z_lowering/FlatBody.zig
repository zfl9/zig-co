//! Flat body output state in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
const Type = @import("../Type.zig");
const AirWriter = @import("./AirWriter.zig");
const FrameLayout = @import("./FrameLayout.zig");
const OriginMarks = @import("./OriginMarks.zig");
const SpliceTables = @import("./SpliceTables.zig");
const ZFnAbi = @import("./ZFnAbi.zig");
const LoadsBefore = SpliceTables.LoadsBefore;
const StoreByDef = SpliceTables.StoreByDef;
const ResultPointer = FrameLayout.ResultPointer;

/// The material the emission half of one zfn body owns: the ABI base refs, the writer and output
/// body list, the origin marks, the prologue splice tables, and the frame/result access material.
/// Phase order lives in `Session`; this object only holds the emitted state.
const FlatBody = @This();

/// Cached ABI refs and pointer types shared by the prologue and emitter.
base_refs: ZFnAbi.BaseRefs = undefined,
/// Writer that appends instructions and extra payloads to the AIR.
writer: AirWriter,
/// Emitted body under construction, in the order the pipeline lays instructions down.
emitted_body: std.ArrayListUnmanaged(Air.Inst.Index) = .empty,
/// The emitter's claim about which instruction each run of `emitted_body` implements.
member_marks: std.ArrayListUnmanaged(OriginMarks.Mark) = .empty,
/// Most general child frame type across call sites; null for a leaf body.
child_ty: ?Type = null,
/// Frame and pc pointers laid down by the prologue for the emitter.
frame_access: FrameLayout.FrameAccess = undefined,
/// Caller result pointer material for this body; null when the result has no runtime bits.
result_ptr: ?ResultPointer = null,
/// Load splice table filled by the prologue and consumed by the emitter.
loads_before: LoadsBefore = .{},
/// Store splice table filled by the prologue and consumed by the emitter.
store_by_def: StoreByDef = .{},
/// Cancel cleanups spliced onto call sites; `verify` compares the count with the body tree's total.
cleanup_bodies_spliced: u32 = 0,

pub fn init(self: *FlatBody, sema: *Sema) void {
    self.* = .{ .writer = .{ .sema = sema } };
}

pub fn deinit(self: *FlatBody, gpa: std.mem.Allocator) void {
    self.store_by_def.deinit(gpa);
    self.loads_before.deinit(gpa);
    self.emitted_body.deinit(gpa);
    self.member_marks.deinit(gpa);
}
