//! Emission splice tables in the lowering pass.
//!
//! The prologue records where a parked value's store and reload instructions sit, the pipeline
//! owns both tables, and the emitter replays them around the lowered body. Keeping the pair in a
//! leaf module gives those instructions one contract without making a report module own emission
//! material.

const std = @import("std");
const Air = @import("../Air.zig");

/// Loads to splice in front of a reader, keyed by the reader. A value crossing a suspension is
/// read back where it stands, and more than one slot can deliver the same instruction, so a
/// reader may hold several loads.
pub const LoadsByUser = std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index));

/// Store that fills a spilled definition's slot, keyed by the definition. The emitter looks one
/// up to replay the store after the lowered definition, so a read reached from a continuation
/// goes through the slot that store already filled.
pub const StoreByDef = std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index);
