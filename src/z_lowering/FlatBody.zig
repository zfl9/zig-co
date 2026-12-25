//! Flat body output state in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");
const Sema = @import("../Sema.zig");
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
/// Frame and pc pointers laid down by the prologue for the emitter.
frame_access: FrameLayout.FrameAccess = undefined,
/// Caller result pointer material for this body; null when the result has no runtime bits.
result_ptr: ?ResultPointer = null,
/// Prologue-built field pointer for a framed `ret_frame_slot`; the emitter loads through it at terminal
/// `ret_load`. Null until the prologue builds it.
ret_frame_slot_ptr: ?Air.Inst.Index = null,
/// Shared entry-zone `StackParams` storage alloca emitted by the prologue; null when no call site
/// passes a stack tuple.
zcall_stack_params_alloc: ?Air.Inst.Index = null,
/// Shared entry-zone call-result byte alloca emitted by the prologue; null when no stack-placed
/// call-result site exists.
call_result_stack_alloc: ?Air.Inst.Index = null,
/// Typed call-result pointers into the shared entry-zone alloca, emitted by the prologue for the
/// stack-placed `.z_call` sites and consumed by the emitter and reader loads.
call_result_stack: std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index) = .empty,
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
    self.call_result_stack.deinit(gpa);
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

/// Shared `StackParams` alloca emitted by the prologue, or null when no call site takes one.
pub fn zcallStackParamsAlloc(self: *const FlatBody) ?Air.Inst.Index {
    return self.zcall_stack_params_alloc;
}

/// Shared call-result byte alloca emitted by the prologue, or null when no site takes it.
pub fn callResultStackAlloc(self: *const FlatBody) ?Air.Inst.Index {
    return self.call_result_stack_alloc;
}

/// Reserve the map slots for every stack-placed call-result site before the prologue emits or
/// records any of their typed pointers.
pub fn reserveCallResultStackPtrs(self: *FlatBody, gpa: std.mem.Allocator, count: u32) std.mem.Allocator.Error!void {
    try self.call_result_stack.ensureUnusedCapacity(gpa, count);
}

/// Record one stack-placed call-result site's typed pointer; capacity was reserved by the caller.
pub fn addCallResultStackPtr(self: *FlatBody, z_inst: Air.Inst.Index, ptr: Air.Inst.Index) void {
    self.call_result_stack.putAssumeCapacityNoClobber(z_inst, ptr);
}

/// Typed pointer a stack-placed call-result site hands its callee and its readers load through.
pub fn callResultStackPtr(self: *const FlatBody, z_inst: Air.Inst.Index) ?Air.Inst.Index {
    return self.call_result_stack.get(z_inst);
}

/// Number of stack-placed call-result sites whose typed pointer the prologue emitted.
pub fn callResultStackPtrCount(self: *const FlatBody) usize {
    return self.call_result_stack.count();
}
