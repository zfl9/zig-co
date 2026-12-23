//! Emission splice tables in the lowering pass.
//!
//! Two instructions are built before the body is walked and laid into it later: the store that
//! fills a value's slot, and the loads that read such a value back. `BodyPrologue` decides which
//! values and reads need one; `FlatBody` owns both tables; the emitter lays each entry down --
//! a store directly behind its definition, a load directly in front of the instruction it was
//! registered against. The pair lives in a leaf module because all three need it and none of them
//! is the right host: the prologue writes what the emitter reads.
//!
//! The prologue is the only writer and finishes before the emitter runs, so a lookup that answers
//! nothing means "no splice for this instruction", never "the tables are not filled yet". The
//! emitter is the only reader and lays every entry down; `Emitter.assertSplicesLaid` compares each
//! table's total with what the walk laid, so a registration whose anchor the walk never reached
//! fails instead of leaving the instruction unemitted. The entries are instruction indices; the
//! instructions themselves live in `sema.air_instructions` and enter the emitted body only where the
//! emitter lays them down. A key may also be a lowered-try stand-in, which no body lists.
//!
//! Hash maps rather than dense tables (`InstTable`/`UsersIndex`) because the key space is the
//! instructions the prologue happened to splice for, a sparse subset of the AIR; a dense table
//! would answer for every instruction and pay an array slot for the ones with no splice.

const std = @import("std");
const Air = @import("../Air.zig");
const alwaysAssert = @import("./FailureChannel.zig").alwaysAssert;

/// Ordered prefix splices laid down in front of an instruction, in the order `add` recorded them.
///
/// The key is the instruction the splices must precede. That is usually a reader of the value, but
/// a preheader hoists one load above its readers and keys on the container that opens the loop. One
/// instruction can read values that sit in different slots, so `add` appends; a list is never
/// replaced.
///
/// A frame parameter load reads a slot pointer the prologue laid down before the body, while a stack
/// parameter registers an ordered fragment (tuple field pointer derivation, field load and possibly
/// its debug value record) at the reader anchor. Emission therefore lays the list in registration
/// order; within one stack fragment every instruction depends on the ones before it.
pub const LoadsBefore = struct {
    entries: Map = .empty,

    const Map = std.AutoHashMapUnmanaged(Air.Inst.Index, std.ArrayListUnmanaged(Air.Inst.Index));

    pub fn deinit(self: *LoadsBefore, gpa: std.mem.Allocator) void {
        var it = self.entries.valueIterator();
        while (it.next()) |loads| loads.deinit(gpa);
        self.entries.deinit(gpa);
    }

    /// Append `load` to the list laid down in front of `before`, keeping the loads already there.
    /// A failed allocation leaves no empty map entry behind: the new list is staged locally until
    /// it owns the load, then inserted without another fallible step.
    pub fn add(self: *LoadsBefore, gpa: std.mem.Allocator, before: Air.Inst.Index, load: Air.Inst.Index) std.mem.Allocator.Error!void {
        if (self.entries.getPtr(before)) |loads| {
            return loads.append(gpa, load);
        }
        try self.entries.ensureUnusedCapacity(gpa, 1);
        var loads: std.ArrayListUnmanaged(Air.Inst.Index) = .empty;
        errdefer loads.deinit(gpa);
        try loads.append(gpa, load);
        self.entries.putAssumeCapacityNoClobber(before, loads);
    }

    /// The loads laid down in front of `before`, in registration order; null when it has none.
    pub fn get(self: *const LoadsBefore, before: Air.Inst.Index) ?[]const Air.Inst.Index {
        const loads = self.entries.get(before) orelse return null;
        return loads.items;
    }

    /// Total splices registered. `Emitter.assertSplicesLaid` compares it with the splices the walk
    /// laid down, so a registration no anchor ever reached fails instead of leaving it unemitted.
    pub fn totalLoads(self: *const LoadsBefore) u32 {
        var total: u32 = 0;
        var it = self.entries.valueIterator();
        while (it.next()) |loads| total += @intCast(loads.items.len);
        return total;
    }

    /// The anchor one registered splice instruction is laid down in front of, or null when the
    /// instruction was not registered. The debug pass asks this of a field pointer a stack-parameter
    /// load derived, so its dominance question reads the anchor that emits it rather than the
    /// prologue list it is not part of.
    pub fn anchorOf(self: *const LoadsBefore, inst: Air.Inst.Index) ?Air.Inst.Index {
        var it = self.entries.iterator();
        while (it.next()) |entry| {
            for (entry.value_ptr.items) |candidate| {
                if (candidate == inst) return entry.key_ptr.*;
            }
        }
        return null;
    }
};

/// Store that parks a definition into its slot, keyed by the definition. The emitter lays it down
/// directly behind the definition -- behind the two stand-ins when the definition is a lowered-try
/// payload -- so a read a suspension separates from the definition reloads a slot the store has
/// already filled.
///
/// One store per definition: `BodyPrologue.emitSpills` is the only writer and visits each spilled
/// definition once. A second `set` would replace the first store, leaving the earlier instruction
/// unemitted, so the write side rejects it here instead of settling by last write.
pub const StoreByDef = struct {
    entries: Map = .empty,

    const Map = std.AutoHashMapUnmanaged(Air.Inst.Index, Air.Inst.Index);

    pub fn deinit(self: *StoreByDef, gpa: std.mem.Allocator) void {
        self.entries.deinit(gpa);
    }

    /// Record the store that fills `def`'s slot. A second store for the same definition is an
    /// internal error, so this rejects it instead of dropping the first (see the type doc).
    pub fn set(self: *StoreByDef, gpa: std.mem.Allocator, def: Air.Inst.Index, store: Air.Inst.Index) std.mem.Allocator.Error!void {
        const entry = try self.entries.getOrPut(gpa, def);
        alwaysAssert(!entry.found_existing, "splice store claimed twice: def={d}", .{@intFromEnum(def)});
        entry.value_ptr.* = store;
    }

    /// The store that fills `def`'s slot; null when `def` is not spilled.
    pub fn get(self: *const StoreByDef, def: Air.Inst.Index) ?Air.Inst.Index {
        return self.entries.get(def);
    }

    /// Total stores registered, the counterpart of `LoadsBefore.totalLoads`.
    pub fn totalStores(self: *const StoreByDef) u32 {
        return self.entries.count();
    }
};

test "LoadsBefore.add leaves no empty entry when its allocation fails" {
    const Case = struct {
        fn run(gpa: std.mem.Allocator) !void {
            var loads: LoadsBefore = .{};
            defer loads.deinit(gpa);
            const reader: Air.Inst.Index = @enumFromInt(3);
            const load: Air.Inst.Index = @enumFromInt(11);
            loads.add(gpa, reader, load) catch |err| {
                try std.testing.expectEqual(@as(usize, 0), loads.entries.count());
                return err;
            };
            try std.testing.expectEqual(@as(u32, 1), loads.totalLoads());
        }
    };
    try std.testing.checkAllAllocationFailures(std.testing.allocator, Case.run, .{});
}

test "LoadsBefore.add appends per anchor and deinit frees every list" {
    const gpa = std.testing.allocator;
    var loads: LoadsBefore = .{};
    defer loads.deinit(gpa);
    const reader: Air.Inst.Index = @enumFromInt(3);
    const first: Air.Inst.Index = @enumFromInt(11);
    const second: Air.Inst.Index = @enumFromInt(12);
    try loads.add(gpa, reader, first);
    try loads.add(gpa, reader, second);
    const got = loads.get(reader).?;
    try std.testing.expectEqual(@as(usize, 2), got.len);
    try std.testing.expectEqual(first, got[0]);
    try std.testing.expectEqual(second, got[1]);
    try std.testing.expect(loads.get(@enumFromInt(4)) == null);
    try std.testing.expectEqual(@as(u32, 2), loads.totalLoads());
}

test "StoreByDef.get answers only the definitions that were set" {
    const gpa = std.testing.allocator;
    var stores: StoreByDef = .{};
    defer stores.deinit(gpa);
    const def: Air.Inst.Index = @enumFromInt(7);
    const store: Air.Inst.Index = @enumFromInt(9);
    try stores.set(gpa, def, store);
    try std.testing.expectEqual(store, stores.get(def).?);
    try std.testing.expect(stores.get(@enumFromInt(8)) == null);
    try std.testing.expectEqual(@as(u32, 1), stores.totalStores());
}
