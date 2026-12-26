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

/// Append one instruction to the emitted body in output order.
pub fn appendEmitted(self: *FlatBody, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.emitted_body.append(gpa, inst);
}

/// Append several instructions to the emitted body in output order.
pub fn appendEmittedSlice(self: *FlatBody, gpa: std.mem.Allocator, insts: []const Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.emitted_body.appendSlice(gpa, insts);
}

/// Emitted instructions laid down so far, in output order. The slice borrows the owner's list:
/// it stays valid until the next `appendEmitted`/`appendEmittedSlice` (which may regrow the list)
/// or `deinit`, so callers consume it in the statement that needs it.
pub fn emittedBody(self: *const FlatBody) []const Air.Inst.Index {
    return self.emitted_body.items;
}

/// Number of instructions laid down in the emitted body so far.
pub fn emittedBodyLen(self: *const FlatBody) usize {
    return self.emitted_body.items.len;
}

/// Whether this instruction is already laid down in the emitted body.
pub fn hasEmitted(self: *const FlatBody, inst: Air.Inst.Index) bool {
    return std.mem.indexOfScalar(Air.Inst.Index, self.emitted_body.items, inst) != null;
}

/// The last instruction laid down in the emitted body, or null while it is empty.
pub fn lastEmitted(self: *const FlatBody) ?Air.Inst.Index {
    const items = self.emitted_body.items;
    if (items.len == 0) return null;
    return items[items.len - 1];
}

/// Open an origin run at the current output position for `inst`.
pub fn markEmitted(self: *FlatBody, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.member_marks.append(gpa, .{ .pos = @intCast(self.emitted_body.items.len), .inst = inst });
}

/// Origin marks recorded over the emitted body, in output order. The slice borrows the owner's
/// list: it stays valid until the next `markEmitted` (which may regrow the list) or `deinit`.
pub fn memberMarks(self: *const FlatBody) []const OriginMarks.Mark {
    return self.member_marks.items;
}

/// Record the prologue's field pointer for a framed `ret_frame_slot`.
pub fn setRetFrameSlotPtr(self: *FlatBody, inst: Air.Inst.Index) void {
    self.ret_frame_slot_ptr = inst;
}

/// Prologue-built field pointer for a framed `ret_frame_slot`, or null before the prologue builds it.
pub fn retFrameSlotPtr(self: *const FlatBody) ?Air.Inst.Index {
    return self.ret_frame_slot_ptr;
}

/// Record the shared entry-zone `StackParams` alloca emitted by the prologue.
pub fn setZCallStackParamsAlloc(self: *FlatBody, inst: Air.Inst.Index) void {
    self.zcall_stack_params_alloc = inst;
}

/// Shared `StackParams` alloca emitted by the prologue, or null when no call site takes one.
pub fn zcallStackParamsAlloc(self: *const FlatBody) ?Air.Inst.Index {
    return self.zcall_stack_params_alloc;
}

/// Record the shared entry-zone call-result byte alloca emitted by the prologue.
pub fn setCallResultStackAlloc(self: *FlatBody, inst: Air.Inst.Index) void {
    self.call_result_stack_alloc = inst;
}

/// Shared call-result byte alloca emitted by the prologue, or null when no site takes it.
pub fn callResultStackAlloc(self: *const FlatBody) ?Air.Inst.Index {
    return self.call_result_stack_alloc;
}

/// Record one stack-placed call-result site's typed pointer.
pub fn addCallResultStackPtr(self: *FlatBody, gpa: std.mem.Allocator, z_inst: Air.Inst.Index, ptr: Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.call_result_stack.putNoClobber(gpa, z_inst, ptr);
}

/// Typed pointer a stack-placed call-result site hands its callee and its readers load through.
pub fn callResultStackPtr(self: *const FlatBody, z_inst: Air.Inst.Index) ?Air.Inst.Index {
    return self.call_result_stack.get(z_inst);
}

/// Number of stack-placed call-result sites whose typed pointer the prologue emitted.
pub fn callResultStackPtrCount(self: *const FlatBody) usize {
    return self.call_result_stack.count();
}

/// Record that a user load was forwarded to an earlier load of the same `alloc`.
pub fn markAllocLoadForwarded(self: *FlatBody, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.alloc_forwarded_loads.put(gpa, inst, {});
}

/// Whether the prologue forwarded this user load to an earlier load of the same `alloc`.
pub fn isAllocLoadForwarded(self: *const FlatBody, inst: Air.Inst.Index) bool {
    return self.alloc_forwarded_loads.contains(inst);
}

/// Record that the prologue dropped this debug record from its emitted position.
pub fn markDebugDropped(self: *FlatBody, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.debug_dropped.put(gpa, inst, {});
}

/// Whether the prologue dropped this debug record from its emitted position.
pub fn isDebugDropped(self: *const FlatBody, inst: Air.Inst.Index) bool {
    return self.debug_dropped.contains(inst);
}

/// Register the readers of a framed resume value that the save's payload load serves directly.
/// The entry reserves the map slot before creating the owned reader list, so an allocation
/// failure leaves the map untouched and the transferred list is released on the error path.
pub fn addResumeValueSaveReaders(self: *FlatBody, gpa: std.mem.Allocator, inst: Air.Inst.Index, readers: []const Air.Inst.Index) std.mem.Allocator.Error!void {
    if (readers.len == 0) return;
    if (self.resume_value_save_readers.getPtr(inst)) |existing| {
        try existing.appendSlice(gpa, readers);
        return;
    }
    try self.resume_value_save_readers.ensureUnusedCapacity(gpa, 1);
    var owned_readers: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
    errdefer owned_readers.deinit(gpa);
    try owned_readers.appendSlice(gpa, readers);
    self.resume_value_save_readers.putAssumeCapacityNoClobber(inst, owned_readers);
}

/// Readers registered for `inst`'s save payload load, or null when none were registered. The
/// slice borrows the map-owned list: it stays valid until the next `addResumeValueSaveReaders`
/// call (which may regrow the list or move the map) or `deinit`; the prologue is the only writer,
/// so after it returns the slice is read-only for the emission walk.
pub fn resumeValueSaveReaders(self: *const FlatBody, inst: Air.Inst.Index) ?[]const Air.Inst.Index {
    const readers = self.resume_value_save_readers.get(inst) orelse return null;
    return readers.items;
}

/// Record the number of cancel cleanup bodies this emission laid down.
pub fn setCleanupBodiesEmitted(self: *FlatBody, count: u32) void {
    self.cleanup_bodies_emitted = count;
}

/// Number of cancel cleanup bodies this emission laid down.
pub fn cleanupBodiesEmitted(self: *const FlatBody) u32 {
    return self.cleanup_bodies_emitted;
}
