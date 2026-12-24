//! Spawn-added stack allocation owner in the lowering pass.

const std = @import("std");
const Air = @import("../Air.zig");

/// Per-site `.alloc` instructions a spawn expansion appended for its `StackParams` tuple. They are
/// per-drive stack storage the flat emitter lays at their body positions, distinct from source
/// allocs in `ValueRequests.alloc_insts` and from `CallSites`' shared `StackParams` alloca. LLVM
/// lifts every AIR `alloc` to the function entry block, so a spawn site inside a loop still owns
/// one static stack slot.
///
/// The owner is a small Session child because the lifecycle belongs to spawn expansion: the set is
/// empty until `Session.expandSpawn` registers each appended instruction, then survives the plan
/// rebuild and is read through the Storage view during prologue, emission, audit, and rebuild proof.
const SpawnAllocs = @This();

alloc_insts: std.AutoHashMapUnmanaged(Air.Inst.Index, void) = .empty,

pub fn deinit(self: *SpawnAllocs, gpa: std.mem.Allocator) void {
    self.alloc_insts.deinit(gpa);
}

/// Register one spawn-appended `.alloc` instruction.
pub fn add(self: *SpawnAllocs, gpa: std.mem.Allocator, inst: Air.Inst.Index) std.mem.Allocator.Error!void {
    try self.alloc_insts.put(gpa, inst, {});
}

/// Whether the spawn expansion registered this `.alloc` instruction.
pub fn contains(self: *const SpawnAllocs, inst: Air.Inst.Index) bool {
    return self.alloc_insts.contains(inst);
}
