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
/// Prologue-built field pointer for a framed `ret_slot`; the emitter loads through it at terminal
/// `ret_load`. Null until the prologue builds it.
ret_slot_ptr: ?Air.Inst.Index = null,
/// Load splice table filled by the prologue and consumed by the emitter.
loads_before: LoadsBefore = .{},
/// Store splice table filled by the prologue and consumed by the emitter.
store_by_def: StoreByDef = .{},
/// Loads the prologue forwarded to an earlier load of the same `alloc`; the emitter skips each
/// dropped load because every former reader already names the surviving load.
alloc_forwarded_loads: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Debug records the prologue decided not to lay down; the emitter skips them, so the set is
/// the reason the record is absent rather than a second placement decision.
debug_dropped: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,
/// Readers of a framed resume value that the save's own payload load serves directly. The save
/// runs at the yield's continuation, so a reader laid down after it without another suspension
/// finds this drive's value still in `.resuming`; the emitter points these readers at the save's
/// payload load when it lays the save. Every other reader stays in the slot-load groups.
resume_value_save_readers: std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index)) = .empty,
/// Cancel cleanup bodies laid down by the emitter; `verify` compares the count with the body tree's total.
cleanup_bodies_emitted: u32 = 0,

pub fn init(sema: *Sema) FlatBody {
    return .{ .writer = .{ .sema = sema } };
}

pub fn deinit(self: *FlatBody, gpa: std.mem.Allocator) void {
    var save_readers_it = self.resume_value_save_readers.valueIterator();
    while (save_readers_it.next()) |readers| readers.deinit(gpa);
    self.resume_value_save_readers.deinit(gpa);
    self.debug_dropped.deinit(gpa);
    self.alloc_forwarded_loads.deinit(gpa);
    self.store_by_def.deinit(gpa);
    self.loads_before.deinit(gpa);
    self.emitted_body.deinit(gpa);
    self.member_marks.deinit(gpa);
}
